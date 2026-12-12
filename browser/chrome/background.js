// 接管网页下载，宿主失败时把下载交回原浏览器。
const hostName = "com.yafaya.rainkeep";

async function hello() {
  try {
    const reply = await chrome.runtime.sendNativeMessage(hostName, { type: "hello" });
    if (reply?.ok !== true) throw new Error(reply?.error || "宿主未确认连接");
  } catch (error) {
    console.error("拾雨宿主连接失败。", error.message);
  }
}

chrome.runtime.onInstalled.addListener(hello);
chrome.runtime.onStartup.addListener(hello);

// 成功转交宿主后，在工具栏图标上短暂显示对勾；角标出错不影响接管流程。
async function flashBadge() {
  try {
    await chrome.action.setBadgeBackgroundColor({ color: "#34c759" });
    await chrome.action.setBadgeText({ text: "✓" });
    await new Promise((resolve) => setTimeout(resolve, 1500));
    await chrome.action.setBadgeText({ text: "" });
  } catch (error) {
    console.error("拾雨角标更新失败。", error.message);
  }
}

// onCreated 时浏览器可能还没定下保存路径（「另存为」对话框还开着），等它定下或下载结束。
function settledPath(item) {
  if (item.filename) return Promise.resolve(item.filename);
  return new Promise((resolve) => {
    const listener = (delta) => {
      if (delta.id !== item.id || (!delta.filename?.current && !delta.state)) return;
      chrome.downloads.onChanged.removeListener(listener);
      resolve(delta.filename?.current || "");
    };
    chrome.downloads.onChanged.addListener(listener);
  });
}

// 宿主确认前保留浏览器原任务，失败时原地恢复，保留另存为位置和原始请求。
async function takeOver(item) {
  if (item.incognito || item.byExtensionId === chrome.runtime.id) return;
  const pendingPath = await settledPath(item);
  const [settled] = await chrome.downloads.search({ id: item.id });
  if (!settled || settled.paused) return;
  item = settled;
  const url = item.finalUrl || item.url;
  if (!/^https?:\/\//i.test(item.url) || !/^https?:\/\//i.test(url)) return;
  const path = item.filename || pendingPath;
  const filename = path.split("/").pop();
  const originalPath = new URL(item.url).pathname;
  const originalTorrent = /\.torrent$/i.test(originalPath);
  const torrent = originalTorrent || /\.torrent$/i.test(new URL(url).pathname) || /\.torrent$/i.test(filename || "");
  if (item.state !== "in_progress" && !(torrent && item.state === "complete")) return;
  const { enabled } = await chrome.storage.local.get({ enabled: true });
  if (!enabled) return;

  let paused = false;
  try {
    if (item.state === "in_progress") {
      try {
        await chrome.downloads.pause(item.id);
        paused = true;
      } catch {
        // 小种子可能在暂停之前已经落盘，这种情况保留原件。
        const [current] = await chrome.downloads.search({ id: item.id });
        if (current?.state !== "complete" || !torrent) return;
      }
    }
    const cookies = await chrome.cookies.getAll({ url });
    if (paused) {
      // 取 Cookie 时用户可能已经取消或自行恢复了下载。
      const [current] = await chrome.downloads.search({ id: item.id });
      if (current?.state === "complete" && torrent) paused = false;
      else if (current?.state !== "in_progress" || !current.paused) return;
    }
    const response = await chrome.runtime.sendNativeMessage(hostName, {
      url,
      referrer: item.referrer || undefined,
      filename: originalTorrent && !/\.torrent$/i.test(filename || "") ? originalPath.split("/").pop() : filename || undefined,
      directory: path.slice(0, path.lastIndexOf("/")) || undefined,
      cookies: cookies.map(({ name, value }) => name + "=" + value).join("; ") || undefined,
      userAgent: navigator.userAgent,
    });
    if (response?.ok !== true) throw new Error(response?.error || "宿主未确认接管");
  } catch (error) {
    console.error("拾雨接管失败，交回浏览器。", error.message);
    if (paused) await chrome.downloads.resume(item.id);
    return;
  }
  flashBadge();
  // 已交给拾雨，即使清理浏览器记录失败也不能再启动第二份下载。
  if (paused) {
    await chrome.downloads.cancel(item.id);
    await chrome.downloads.erase({ id: item.id });
  }
}

chrome.downloads.onCreated.addListener((item) => {
  takeOver(item).catch((error) => console.error("浏览器下载操作失败。", error.message));
});
