// Claude 電腦版專用狀態檔。格式說明見 AGENTS.md
window.AI_STATUS.claude = {
  state: "執行中",
  task: "改成開工時也上傳狀態",
  done: "已讀完規則，這次開工先上傳狀態檔當測試",
  files: ["AGENTS.md", "dashboard.html", "HANDOFF.md", "status/claude.js"],
  next: "改 AGENTS.md 和看板工作單的上傳規則",
  updated: "2026-12-25 23:02",
  log: [
    { time: "2026-12-25 23:02", text: "開始改成開工時也上傳狀態" },
    { time: "2026-12-25 22:59", text: "看板工作單改成新的上傳規則", done: true },
    { time: "2026-12-25 22:58", text: "開始改看板工作單的上傳規則" },
    { time: "2026-12-25 21:12", text: "上傳到 GitHub 公開倉庫 ai-office，開好手機網址", done: true },
    { time: "2026-12-25 20:59", text: "開始上傳到 GitHub：先安裝 Git" },
    { time: "2026-12-25 20:57", text: "收到上傳 GitHub，等你確認倉庫設定" },
    { time: "2026-12-25 20:56", text: "修好看板手機直式捲動和名字斷行", done: true },
    { time: "2026-12-25 20:54", text: "開始修看板手機直式的兩個問題" },
    { time: "2026-12-25 20:53", text: "檢查完手機直式畫面，等你決定要不要修", done: true },
    { time: "2026-12-25 20:52", text: "開始檢查手機直式畫面" }  ]
};
