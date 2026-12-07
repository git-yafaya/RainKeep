// 接管网页下载，宿主失败时把下载交回原浏览器。
const browserRetries = new Map();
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

// 保存当前 URL 和浏览器分配的下载 ID，区分同时点击的相同链接。
async function returnToBrowser(url) {
  const retry = chrome.downloads.download({ url });
  browserRetries.set(retry, url);
  try {
    await retry;
  } catch (error) {
    browserRetries.delete(retry);
    throw error;
  }
}

// onCreated 和 download() 的完成顺序取决于浏览器。
async function isBrowserRetry(item) {
  for (const [retry, url] of browserRetries) {
    if (url === item.url && await retry.catch(() => undefined) === item.id) {
      browserRetries.delete(retry);
      return true;
    }
  }
  return item.byExtensionId === chrome.runtime.id;
}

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

// 取消后只传递目标站点的 Cookie、文件名和用户选的保存文件夹。
async function takeOver(item) {
  if (item.incognito) return;
  const pendingPath = await settledPath(item);
  const [settled] = await chrome.downloads.search({ id: item.id });
  if (!settled) return;
  item = settled;
  const url = item.finalUrl || item.url;
  if (!/^https?:\/\//i.test(item.url) || !/^https?:\/\//i.test(url) ||
      await isBrowserRetry(item)) return;
  const path = item.filename || pendingPath;
  const filename = path.split("/").pop();
  const originalPath = new URL(item.url).pathname;
  const originalTorrent = /\.torrent$/i.test(originalPath);
  const torrent = originalTorrent || /\.torrent$/i.test(new URL(url).pathname) || /\.torrent$/i.test(filename || "");
  let completed = item.state === "complete";
  if (item.state !== "in_progress" && !(torrent && completed)) return;
  const { enabled } = await chrome.storage.local.get({ enabled: true });
  if (!enabled) return;

  let canceled = false;
  try {
    if (!completed) {
      try {
        await chrome.downloads.cancel(item.id);
        canceled = true;
      } catch (error) {
        const [current] = await chrome.downloads.search({ id: item.id });
        if (current?.state !== "complete") throw error;
      }
      const [current] = await chrome.downloads.search({ id: item.id });
      completed = current?.state === "complete";
      if (completed && !torrent) return;
      if (!completed) await chrome.downloads.erase({ id: item.id });
    }
    const cookies = await chrome.cookies.getAll({ url });
    const response = await chrome.runtime.sendNativeMessage(hostName, {
      url,
      referrer: item.referrer || undefined,
      filename: originalTorrent && !/\.torrent$/i.test(filename || "") ? originalPath.split("/").pop() : filename || undefined,
      directory: path.slice(0, path.lastIndexOf("/")) || undefined,
      cookies: cookies.map(({ name, value }) => name + "=" + value).join("; ") || undefined,
      userAgent: navigator.userAgent,
    });
    if (response?.ok !== true) throw new Error(response?.error || "宿主未确认接管");
    flashBadge();
  } catch (error) {
    console.error("拾雨接管失败，交回浏览器。", error.message);
    if (canceled && !completed) await returnToBrowser(item.url);
  }
}

chrome.downloads.onCreated.addListener((item) => {
  takeOver(item).catch((error) => console.error("浏览器下载操作失败。", error.message));
});
