import * as fs from "node:fs";
import * as path from "node:path";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { Box, Text } from "@earendil-works/pi-tui";

interface RegisterResult {
	block_id: string;
	session_id: string;
	name: string;
	parent_block_id: string | null;
	notify_path: string;
}

interface IncomingMessage {
	id: number;
	from_block_id: string;
	from_name: string;
	from_relation: string;
	reply_target: string;
	body: string;
	created_at: string;
}

function pgnBin(): string {
	return process.env.PIGEON_BIN?.trim() || "pgn";
}

function formatFromLabel(msg: IncomingMessage): string {
	return msg.from_relation === "parent" ? `parent (${msg.from_name})` : msg.from_name;
}

function formatMessageForModel(msg: IncomingMessage): string {
	return [
		`[pigeon #${msg.id} from: ${formatFromLabel(msg)}]`,
		msg.body,
		`(Reply with: pgn send ${msg.reply_target} "...")`,
	].join("\n\n");
}

function readNotifySignature(notifyPath: string): string | null {
	try {
		const stat = fs.statSync(notifyPath);
		return `${stat.mtimeMs}:${stat.size}`;
	} catch {
		return null;
	}
}

export default function (pi: ExtensionAPI) {
	let watcher: fs.FSWatcher | undefined;
	let pollTimer: ReturnType<typeof setInterval> | undefined;
	let notifyPath: string | undefined;
	let lastNotifySig: string | null = null;
	let agentName: string | undefined;
	let muted = false;
	let closed = false;
	let draining = false;
	let drainQueued = false;
	let syncingSessionName = false;
	let activeCtx: ExtensionContext | undefined;

	function updateStatus(ctx: ExtensionContext | undefined) {
		if (!ctx?.hasUI || !agentName) return;
		const suffix = muted ? " (muted)" : "";
		ctx.ui.setStatus("pigeon", `pgn: ${agentName}${suffix}`);
	}

	function teardown() {
		closed = true;
		if (watcher) {
			watcher.close();
			watcher = undefined;
		}
		if (pollTimer) {
			clearInterval(pollTimer);
			pollTimer = undefined;
		}
		if (activeCtx?.hasUI) {
			activeCtx.ui.setStatus("pigeon", undefined);
		}
		notifyPath = undefined;
		lastNotifySig = null;
		agentName = undefined;
		activeCtx = undefined;
	}

	async function runPgn(args: string[]): Promise<{ ok: true; stdout: string } | { ok: false; error: string }> {
		try {
			const res = await pi.exec(pgnBin(), args, { timeout: 10_000 });
			if (res.code === 0) {
				return { ok: true, stdout: res.stdout };
			}
			const detail = (res.stderr || res.stdout).trim() || `exit code ${res.code}`;
			return { ok: false, error: detail };
		} catch (err) {
			return { ok: false, error: err instanceof Error ? err.message : String(err) };
		}
	}

	async function drainInbox(force = false) {
		if (closed || (muted && !force)) return;
		if (draining) {
			drainQueued = true;
			return;
		}
		draining = true;
		try {
			do {
				drainQueued = false;
				if (closed || (muted && !force)) break;

				if (notifyPath) {
					lastNotifySig = readNotifySignature(notifyPath);
				}

				const res = await runPgn(["recv", "--json"]);
				if (!res.ok || closed) break;

				let messages: IncomingMessage[];
				try {
					messages = JSON.parse(res.stdout) as IncomingMessage[];
				} catch {
					break;
				}

				for (const msg of messages) {
					if (closed) break;
					pi.sendMessage(
						{
							customType: "pigeon",
							content: formatMessageForModel(msg),
							display: true,
							details: msg,
						},
						{
							deliverAs: "followUp",
							triggerTurn: true,
						},
					);
				}
			} while (drainQueued && !closed);
		} finally {
			draining = false;
		}
	}

	function startWatching(targetPath: string) {
		const dir = path.dirname(targetPath);
		const fileName = path.basename(targetPath);
		lastNotifySig = readNotifySignature(targetPath);

		try {
			watcher = fs.watch(dir, (_event, changed) => {
				if (closed) return;
				if (!changed || changed.toString() === fileName) {
					void drainInbox();
				}
			});
			watcher.unref?.();
			watcher.on("error", () => {
				// Fallback polling continues even if the OS watcher drops.
			});
		} catch {
			// Fallback polling handles environments where fs.watch is unavailable.
		}

		pollTimer = setInterval(() => {
			if (closed || muted || !notifyPath) return;
			const sig = readNotifySignature(notifyPath);
			if (sig !== null && sig !== lastNotifySig) {
				lastNotifySig = sig;
				void drainInbox();
			}
		}, 2000);
		pollTimer.unref?.();
	}

	pi.registerMessageRenderer("pigeon", (message, { expanded, outputPad }, theme) => {
		const details = message.details as IncomingMessage | undefined;
		const header = details
			? `[pigeon #${details.id} from: ${formatFromLabel(details)}]`
			: "[pigeon]";
		const body = details ? details.body : typeof message.content === "string" ? message.content : "";

		let rendered = `${theme.fg("accent", header)}\n${body}`;
		if (expanded && details) {
			const meta = `at ${details.created_at} · reply: pgn send ${details.reply_target}`;
			rendered += `\n${theme.fg("dim", meta)}`;
		}

		const box = new Box(outputPad, 1, (t) => theme.bg("customMessageBg", t));
		box.addChild(new Text(rendered, 0, 0));
		return box;
	});

	pi.on("session_start", async (_event, ctx) => {
		teardown();
		// Skip non-interactive print/JSON runs so child `pi -p` calls inside a
		// Rex pane never claim messages belonging to the interactive session.
		if (!ctx.hasUI || !process.env.REX_BLOCK?.trim()) return;

		closed = false;
		activeCtx = ctx;

		const registerArgs = ["register", "--json"];
		const existingPiName = pi.getSessionName()?.trim();
		if (existingPiName && !process.env.PIGEON_NAME?.trim()) {
			registerArgs.push("--name", existingPiName, "--sync-rex");
		}

		const res = await runPgn(registerArgs);
		if (closed) return;
		if (!res.ok) {
			ctx.ui.notify(`pigeon: ${res.error}`, "warning");
			return;
		}

		let info: RegisterResult;
		try {
			info = JSON.parse(res.stdout) as RegisterResult;
		} catch {
			ctx.ui.notify("pigeon: failed to parse register output", "warning");
			return;
		}

		agentName = info.name;
		notifyPath = info.notify_path;

		if (process.env.PIGEON_NAME?.trim() && !pi.getSessionName()) {
			syncingSessionName = true;
			try {
				pi.setSessionName(info.name);
			} finally {
				syncingSessionName = false;
			}
		}

		updateStatus(ctx);
		startWatching(info.notify_path);
		await drainInbox();
	});

	pi.on("session_info_changed", async (event, ctx) => {
		if (closed || syncingSessionName || !notifyPath) return;
		const newName = event.name?.trim();
		if (!newName || newName === agentName) return;

		const res = await runPgn(["rename", newName, "--json"]);
		if (closed) return;
		if (res.ok) {
			agentName = newName;
			updateStatus(ctx);
		} else if (ctx.hasUI) {
			ctx.ui.notify(`pigeon rename failed: ${res.error}`, "warning");
		}
	});

	pi.on("session_shutdown", async () => {
		teardown();
	});

	pi.registerCommand("pgn", {
		description: "Control pigeon messaging (usage: /pgn [ls|mute|unmute|recv])",
		handler: async (args, ctx) => {
			if (!process.env.REX_BLOCK?.trim()) {
				ctx.ui.notify("pigeon is only active inside a Rex pane.", "warning");
				return;
			}

			const sub = args.trim().split(/\s+/)[0] || "ls";
			if (sub === "mute") {
				muted = true;
				updateStatus(ctx);
				ctx.ui.notify("pigeon auto-delivery muted. Use /pgn unmute or /pgn recv.", "info");
				return;
			}
			if (sub === "unmute") {
				muted = false;
				updateStatus(ctx);
				ctx.ui.notify("pigeon auto-delivery resumed.", "info");
				await drainInbox();
				return;
			}
			if (sub === "recv") {
				await drainInbox(true);
				return;
			}
			if (sub === "ls") {
				const res = await runPgn(["ls"]);
				ctx.ui.notify(res.ok ? res.stdout.trim() : `pigeon: ${res.error}`, res.ok ? "info" : "error");
				return;
			}

			ctx.ui.notify("Usage: /pgn [ls|mute|unmute|recv]", "info");
		},
	});
}
