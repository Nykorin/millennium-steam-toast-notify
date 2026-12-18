import { definePlugin, Field } from 'millennium';

/*
 * Steam renders each desktop toast into its own hidden popup window, then its
 * toast loop shows the window and plays a sound. The backend patches that step
 * to call onSteamToast first: for desktop toasts this reads the text and the
 * first image from the rendered popup, sends them to notify-send through the
 * backend, and tells Steam to skip its own popup. Steam still runs the toast's
 * lifecycle (timing, dismissal), just with the window never shown.
 */

type Toast = {
	m_popup?: Window & { SteamClient?: any };
	m_notification?: { notificationID?: number; eType?: number };
};

// Desktop toasts only; in-game overlay toasts are named notificationtoasts_uid<appid>-<id>.
const DESKTOP_TOAST = /^notificationtoasts_\d+_desktop$/;
// Controller toasts draw their icon as SVG, not an image; use the theme's gamepad
// icon for them. Steam's notification types: 63 connected, 64 disconnected.
const CONTROLLER_TYPES = new Set([63, 64]);
const CONTROLLER_TEXT = /^Controller (Connected|Disconnected)$/;
const GAMEPAD_ICON = 'input-gaming';

// Steam has normally rendered the toast when it asks to show it; wait this long at most.
const RENDER_WAIT_MS = 1000;

const log = (msg: string) => {
	console.log(`[steam-toast-notify] ${msg}`);
	backend.log(`[steam-toast-notify] ${msg}`);
};

function readToast(doc: Document): { lines: string[]; icon: string } {
	const text = (doc.body as HTMLElement | null)?.innerText || doc.body?.textContent || '';
	const lines = text
		.split('\n')
		.map((l) => l.trim())
		.filter((l) => l.length > 0);
	const img = Array.from(doc.images).find((i) => /^(https?|data|blob):/.test(i.src));
	return { lines, icon: img?.src ?? '' };
}

const EXT: Record<string, string> = { 'image/png': 'png', 'image/jpeg': 'jpg', 'image/gif': 'gif', 'image/webp': 'webp', 'image/svg+xml': 'svg' };

// Steam serves toast images from https://steamloopback.host, which only Steam can
// reach, so fetch them here and hand the bytes to the backend.
async function iconData(url: string): Promise<{ b64: string; ext: string }> {
	if (!url) return { b64: '', ext: '' };
	try {
		const blob = await (await fetch(url)).blob();
		const dataUrl: string = await new Promise((resolve, reject) => {
			const r = new FileReader();
			r.onload = () => resolve(String(r.result));
			r.onerror = () => reject(r.error);
			r.readAsDataURL(blob);
		});
		return { b64: dataUrl.slice(dataUrl.indexOf(',') + 1), ext: EXT[blob.type] ?? 'png' };
	} catch (e) {
		log(`icon fetch failed for ${url}: ${e}`);
		return { b64: '', ext: '' };
	}
}

async function forward(toast: Toast): Promise<void> {
	const popup = toast.m_popup!;
	const start = performance.now();
	let content = readToast(popup.document);
	while (content.lines.length === 0 && performance.now() - start < RENDER_WAIT_MS) {
		await new Promise((r) => setTimeout(r, 50));
		content = readToast(popup.document);
	}
	if (content.lines.length === 0) {
		log(`toast ${toast.m_notification?.notificationID} has no text; showing Steam's popup`);
		popup.SteamClient?.Window?.ShowWindow();
		return;
	}
	const [summary, ...rest] = content.lines;
	log(`toast ${toast.m_notification?.notificationID} type ${toast.m_notification?.eType}: ${JSON.stringify(content.lines)} icon ${content.icon}`);
	const icon = await iconData(content.icon);
	// Steam puts each part of a toast in its own block ("is playing", "Deadlock"); read as one line.
	const isController = CONTROLLER_TYPES.has(toast.m_notification?.eType ?? -1) || CONTROLLER_TEXT.test(summary);
	const ok = await backend.notify(summary, rest.join(' '), content.icon, icon.b64, icon.ext, isController ? GAMEPAD_ICON : '');
	if (!ok) {
		popup.SteamClient?.Window?.ShowWindow();
	}
}

/** @ffi */
export function onSteamToast(toast: Toast): boolean {
	try {
		const popup = toast?.m_popup;
		if (!popup || !DESKTOP_TOAST.test(popup.document?.title ?? '')) {
			return false;
		}
		forward(toast).catch((e) => {
			log(`forwarding failed: ${e}`);
			popup.SteamClient?.Window?.ShowWindow();
		});
		return true;
	} catch (e) {
		log(`onSteamToast failed: ${e}`);
		return false;
	}
}

const SettingsContent = () => (
	<Field
		label="Steam toasts as desktop notifications"
		description="Steam's desktop toasts are sent through notify-send instead of Steam's own popups."
	/>
);

export default definePlugin(() => {
	log('frontend loaded');
	return {
		title: 'Steam Toasts as Desktop Notifications',
		icon: <span />,
		content: <SettingsContent />,
	};
});
