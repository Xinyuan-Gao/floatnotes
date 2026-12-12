import { en, zh, zhTW } from "@blocknote/core/locales";

const dictionaries = { "zh-Hans": zh, "zh-Hant": zhTW, en };
const supportedLanguages = Object.keys(dictionaries);
const requestedLanguage = window.__floatNotesLanguage;
export const editorLanguage = Object.hasOwn(dictionaries, requestedLanguage) ? requestedLanguage : "zh-Hans";
export const editorDictionary = dictionaries[editorLanguage];
const languageIndex = supportedLanguages.indexOf(editorLanguage);

// Custom editor controls; BlockNote controls use its upstream dictionaries.
const messages = {
  editorTitle: ["悬页编辑器", "懸頁編輯器", "XuanPage editor"],
  placeholder: ["输入 '/' 以使用命令", "輸入 '/' 以使用指令", "Type '/' for commands"],
  insertCalculationResult: ["将结果 {value} 写入正文", "將結果 {value} 寫入正文", "Insert result {value} as text"],
  saveImageFailed: ["图片保存失败", "無法儲存圖片", "Could not save the image"],
  red: ["红", "紅", "Red"],
  orange: ["橙", "橙", "Orange"],
  yellow: ["黄", "黃", "Yellow"],
  green: ["绿", "綠", "Green"],
  blue: ["蓝", "藍", "Blue"],
  purple: ["紫", "紫", "Purple"],
  pink: ["粉", "粉", "Pink"],
  gray: ["灰", "灰", "Gray"],
  textSwatch: ["文字{color}", "文字{color}", "{color} text"],
  highlightSwatch: ["高亮{color}", "醒目提示{color}", "{color} highlight"],
  styleSwatch: ["样式{color}", "樣式{color}", "{color} style text"],
  summarize: ["提炼要点", "擷取重點", "Summarize"],
  rewrite: ["润色改写", "潤飾改寫", "Rewrite"],
  translate: ["中英互译", "中英互譯", "Translate between Chinese and English"],
  explain: ["解释概念", "解釋概念", "Explain concept"],
  checklist: ["转为待办清单", "轉為待辦清單", "Turn into checklist"],
  custom: ["自由指令…", "自訂指令…", "Custom instruction…"],
  bold: ["粗体", "粗體", "Bold"],
  italic: ["斜体", "斜體", "Italic"],
  underline: ["下划线", "底線", "Underline"],
  strike: ["删除线", "刪除線", "Strikethrough"],
  inlineCode: ["行内代码", "行內程式碼", "Inline code"],
  paragraph: ["正文", "正文", "Body"],
  heading1: ["标题 1", "標題 1", "Heading 1"],
  heading2: ["标题 2", "標題 2", "Heading 2"],
  heading3: ["标题 3", "標題 3", "Heading 3"],
  bullets: ["无序列表", "項目符號清單", "Bulleted list"],
  numbered: ["有序列表", "編號清單", "Numbered list"],
  todos: ["待办", "待辦", "Checklist"],
  quote: ["引用", "引用", "Quote"],
  codeBlock: ["代码块", "程式碼區塊", "Code block"],
  textColorOptions: ["字色选项", "文字色彩選項", "Text color options"],
  highlightOptions: ["高亮选项", "醒目提示選項", "Highlight options"],
  paragraphOptions: ["段落字样选项", "段落樣式選項", "Paragraph style options"],
  codeLanguageOptions: ["代码语言选项", "程式語言選項", "Code language options"],
  typography: ["字体与字号", "字型與字級", "Font and size"],
  aiActions: ["选字 AI 指令", "選字 AI 指令", "AI actions for selected text"],
  decreaseFont: ["减小字号", "縮小字級", "Decrease font size"],
  increaseFont: ["增大字号", "放大字級", "Increase font size"],
  inheritedSize: ["继承默认字号", "繼承預設字級", "Inherited font size"],
  ownSize: ["当前样式字号", "目前樣式字級", "Font size for this style"],
  textColor: ["字色", "文字色彩", "Text color"],
  highlight: ["高亮", "醒目提示", "Highlight"],
  reset: ["恢复默认", "恢復預設值", "Restore default"],
  styleSlots: ["段落样式", "段落樣式", "Paragraph styles"],
  promoted: ["已设为全部笔记默认", "已設為所有筆記的預設值", "Set as default for all notes"],
  monospaceHint: ["代码块保持等宽字体", "程式碼區塊維持等寬字型", "Code blocks use a monospaced font"],
  mixedFonts: ["混合字体", "混合字型", "Mixed fonts"],
  inheritParagraph: ["跟随段落", "跟隨段落", "Use paragraph style"],
  selectionOnly: ["仅选中文字", "僅選取文字", "Selected text only"],
  selectionExpired: ["选区已失效，请重新选择", "選取範圍已失效，請重新選取", "Selection expired. Select the text again."],
  editWholeStyle: ["调整整篇同类样式…", "調整整篇同類樣式…", "Edit this style throughout the note…"],
  resetSelectionTypography: ["还原选区字体与字号", "還原選取範圍字型與字級", "Reset selection font and size"],
  applyStyle: ["同步修改本篇全部「{style}」", "同步修改本篇所有「{style}」", "Apply to all {style} blocks in this note"],
  fontSize: ["字号", "字級", "Size"],
  styleMarks: ["样式字形", "樣式字形", "Style emphasis"],
  styleBold: ["样式加粗", "樣式粗體", "Bold style"],
  styleItalic: ["样式斜体", "樣式斜體", "Italic style"],
  styleColor: ["样式字色", "樣式文字色彩", "Style text color"],
  defaultStyleColor: ["样式字色默认", "預設樣式文字色彩", "Default style text color"],
  default: ["默认", "預設值", "Default"],
  inherit: ["跟随全局", "跟隨全域", "Use global default"],
  resetStyle: ["还原「{style}」默认", "還原「{style}」預設值", "Restore default for {style}"],
  promote: ["设为全部笔记默认", "設為所有筆記的預設值", "Use as default for all notes"],
  pinToolbar: ["固定顶部格式栏", "固定頂部格式列", "Pin formatting bar to the top"],
  monospace: ["等宽", "等寬", "Monospace"],
  font: ["字体", "字型", "Font"],
  selectionFormat: ["文字格式", "文字格式", "Text formatting"],
  dockFormat: ["字样与格式", "字樣與格式", "Text and formatting"],
  paragraphs: ["段落", "段落", "Paragraphs"],
  paragraphStyle: ["段落字样", "段落樣式", "Paragraph style"],
  codeLanguage: ["代码语言", "程式語言", "Code language"],
  language: ["语言", "語言", "Language"],
  textStyles: ["文字样式", "文字樣式", "Text styles"],
  colors: ["字色与高亮", "文字色彩與醒目提示", "Text color and highlight"],
  askSelection: ["选字 AI", "選字 AI", "Ask AI about selection"],
};

export const t = (key, values) =>
  messages[key][languageIndex].replace(/\{(\w+)\}/g, (_, name) => values?.[name] ?? "");

export function swatchLabel(kind, color) {
  return t(kind, { color: t(color) });
}
