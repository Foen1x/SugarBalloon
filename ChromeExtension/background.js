const host = "com.foen1x.sugarballoon";
let port;
let candidates = new Map();

function eligible(tab) {
  return Number.isInteger(tab?.id) && !tab.incognito && !tab.active &&
    !tab.highlighted && !tab.pinned && !tab.audible && !tab.discarded &&
    tab.status === "complete" && !tab.pendingUrl && /^https?:\/\//.test(tab.url ?? "");
}

async function toggleConnection() {
  if (port) {
    port.disconnect();
    port = undefined;
    candidates.clear();
    await chrome.action.setBadgeText({text: ""});
    return;
  }

  const connection = chrome.runtime.connectNative(host);
  port = connection;
  connection.onDisconnect.addListener(() => {
    if (port !== connection) return;
    const reason = chrome.runtime.lastError?.message;
    candidates.clear();
    port = undefined;
    chrome.action.setBadgeText({text: reason ? "!" : ""});
    chrome.action.setTitle({title: reason ? "请先打开 SugarBalloon 的 Chrome 清理面板" : "连接 SugarBalloon"});
  });
  connection.onMessage.addListener(async (request) => {
    if (port !== connection || typeof request?.id !== "string") return;
    const respond = (payload) => {
      if (port === connection) connection.postMessage({id: request.id, ...payload});
    };
    try {
      if (request.type === "list") {
        const tabs = (await chrome.tabs.query({})).filter(eligible).slice(0, 300);
        candidates = new Map(tabs.map(tab => [tab.id, {
          window: tab.windowId, url: tab.url, lastAccessed: tab.lastAccessed
        }]));
        respond({tabs: tabs.map(tab => ({
          id: tab.id, title: (tab.title || "未命名标签").slice(0, 280), window: tab.windowId,
          lastAccessed: tab.lastAccessed
        }))});
      } else if (request.type === "discard" && Array.isArray(request.tabs)) {
        const results = [];
        for (const id of [...new Set(request.tabs)].slice(0, 300)) {
          const saved = candidates.get(id);
          candidates.delete(id);
          if (!saved) {
            results.push({id, status: "skipped"});
            continue;
          }
          try {
            const tab = await chrome.tabs.get(id);
            if (!eligible(tab) || tab.windowId !== saved.window || tab.url !== saved.url ||
                tab.lastAccessed !== saved.lastAccessed) {
              results.push({id, status: "changed"});
              continue;
            }
            const updated = await chrome.tabs.discard(id);
            results.push({id, status: updated?.discarded === true ? "discarded" : "failed"});
          } catch {
            results.push({id, status: "failed"});
          }
        }
        respond({results});
      }
    } catch {
      respond({error: "Chrome 无法处理本次请求。"});
    }
  });
  connection.postMessage({type: "ready", version: 1});
  await chrome.action.setBadgeText({text: "ON"});
  await chrome.action.setTitle({title: "已连接 SugarBalloon，点按断开"});
}

chrome.action.onClicked.addListener(toggleConnection);

chrome.tabs.onUpdated.addListener((id, change) => {
  if (change.url !== undefined || change.status === "loading" || change.pinned === true || change.audible === true) {
    candidates.delete(id);
  }
});
chrome.tabs.onActivated.addListener(({tabId}) => candidates.delete(tabId));
chrome.tabs.onRemoved.addListener((id) => candidates.delete(id));
