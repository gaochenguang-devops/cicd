// ==UserScript==
// @name         JFrog Artifactory 中文界面（本环境）
// @namespace    cicd.local
// @version      1.0
// @description  Artifactory 官方没有中文语言包，本脚本在浏览器侧做界面中文化：菜单/按钮/字段英→中替换，可随时关闭（Alt+J）
// @match        http://192.168.200.12:30092/*
// @match        http://192.168.200.12:30100/*
// @match        https://artifactory.corp.local/*
// @run-at       document-idle
// @grant        none
// ==/UserScript==

/*
 * 为什么是浏览器脚本而不是服务端汉化：
 *   1) Artifactory 7.x 的 Web UI 是 Vue 单页应用，打包产物里没有 i18n/locale 资源（实测：抓 /ui/ 首页，
 *      zh-CN / i18n / locale 关键字命中 0），官方 General Settings 里也只有日期格式、Logo、公告文案，
 *      没有语言选项 —— 所以"装个中文语言包"这条路不存在。
 *   2) 本环境是 OSS 版，仓库描述/公告这类配置接口直接返回
 *      "This REST API is available only in Artifactory Pro"。
 *   => 唯一低风险且可回退的做法是浏览器侧翻译：不动服务端、升级 Artifactory 也不影响业务。
 *
 * 用法：
 *   Chrome/Edge 安装 Tampermonkey → 新建脚本 → 粘贴本文件 → 保存；打开 Artifactory 即生效。
 *   Alt+J 切换中文化开关（关闭后刷新恢复英文）。
 *   Alt+H 切换"隐藏未部署产品入口"（默认开启，隐藏 Distribution / Pipelines / Xray —— 本环境没装，点进去必然 404）。
 * 维护：
 *   词条在 DICT 里，按需增删；只替换"整段文本完全相等"的节点，不做子串替换，避免把 URL/仓库名改坏。
 */

(function () {
  'use strict';

  const DICT = {
    // 一级导航 / 平台
    'Home': '首页',
    'Platform': '平台',
    'Artifacts': '制品',
    'Repositories': '仓库',
    'Packages': '软件包',
    'Builds': '构建',
    'Search': '搜索',
    'Administration': '管理',
    'Monitoring': '监控',
    'Application': '应用',
    'Welcome': '欢迎',
    // 仓库
    'Repository': '仓库',
    'Local': '本地',
    'Remote': '远程',
    'Virtual': '虚拟',
    'Repository Key': '仓库标识',
    'Package Type': '包类型',
    'Repository Layout': '仓库布局',
    'Set Me Up': '快速接入',
    'Deploy': '部署',
    'Upload': '上传',
    'Download': '下载',
    'Delete': '删除',
    'Copy': '复制',
    'Move': '移动',
    'Rename': '重命名',
    'Properties': '属性',
    'Artifact Browser': '制品浏览',
    'Tree Browser': '目录浏览',
    'Package Explorer': '包浏览',
    'Native Browser': '原生浏览',
    // 通用操作
    'Edit': '编辑',
    'Save': '保存',
    'Cancel': '取消',
    'Close': '关闭',
    'Apply': '应用',
    'Create': '创建',
    'New': '新建',
    'Add': '添加',
    'Remove': '移除',
    'Refresh': '刷新',
    'Reload': '重新加载',
    'Retry': '重试',
    'Confirm': '确认',
    'Yes': '是',
    'No': '否',
    'OK': '确定',
    'Back': '返回',
    'Next': '下一步',
    'Previous': '上一步',
    'More': '更多',
    'Expand': '展开',
    'Collapse': '收起',
    'Filter': '筛选',
    'Filters': '筛选条件',
    'Sort': '排序',
    'Reset': '重置',
    'Clear': '清空',
    'Select All': '全选',
    'Actions': '操作',
    'Help': '帮助',
    'Documentation': '文档',
    'About': '关于',
    // 列表/字段
    'Name': '名称',
    'Type': '类型',
    'Size': '大小',
    'Status': '状态',
    'Details': '详情',
    'Description': '描述',
    'Path': '路径',
    'Created': '创建时间',
    'Modified': '修改时间',
    'Created By': '创建人',
    'Modified By': '修改人',
    'Last Updated': '最近更新',
    'Last Downloaded': '最近下载',
    'Last Modified': '最近修改',
    'Updated': '更新时间',
    'Checksums': '校验和',
    'SHA-256': 'SHA-256 校验值',
    'SHA-1': 'SHA-1 校验值',
    'MD5': 'MD5 校验值',
    'Total': '总计',
    'Items': '条目',
    'Binaries': '二进制文件',
    'Files': '文件',
    'Folders': '目录',
    'File': '文件',
    'Folder': '目录',
    'Empty': '空',
    'Loading...': '加载中…',
    'No results found': '未找到结果',
    'Results': '结果',
    'Overview': '概览',
    'General': '常规',
    'Settings': '设置',
    'Configuration': '配置',
    'Storage': '存储',
    'Summary': '汇总',
    // 构建 / 制品
    'Build Info': '构建信息',
    'Build Name': '构建名称',
    'Build Number': '构建号',
    'Environment': '环境',
    'Version': '版本',
    'License': '许可证',
    'Modules': '模块',
    'Dependencies': '依赖',
    'Issues': '问题',
    // 安全
    'Security': '安全',
    'Users': '用户',
    'Groups': '用户组',
    'Permissions': '权限',
    'Roles': '角色',
    'Identity and Access': '身份与访问',
    'Access Tokens': '访问令牌',
    'Access Token': '访问令牌',
    'Generate': '生成',
    'Revoke': '撤销',
    'Expires': '过期时间',
    'Never': '永不',
    'Username': '用户名',
    'Password': '密码',
    'Log in': '登录',
    'Log out': '退出登录',
    'Sign in': '登录',
    'Sign In': '登录',
    'Log In': '登录',
    'Remember me': '记住我',
    'Admin': '管理员',
    'Member': '成员',
    'Owner': '所有者',
    'Read': '读取',
    'Write': '写入',
    'Manage': '管理',
    'Annotate': '标注',
    'Anonymous': '匿名访问',
    // 运维
    'Logs': '日志',
    'Maintenance': '维护',
    'Backup': '备份',
    'System': '系统',
    'Services': '服务',
    'Health': '健康状态',
    'Enabled': '已启用',
    'Disabled': '已禁用',
    'Online': '在线',
    'Offline': '离线'
  };

  const ATTRS = ['placeholder', 'title', 'aria-label', 'data-tooltip'];
  const SKIP_TAGS = new Set(['SCRIPT', 'STYLE', 'TEXTAREA', 'CODE', 'PRE']);
  const MARK = 'data-zht';

  // 本环境没部署、点进去必然 404 的平台产品（Distribution / Pipelines / Xray）。
  // 平台 UI 是同一套前端，未部署的产品入口照样显示，点开就是空白/转圈 —— 这里直接隐藏，眼不见。
  // 想显示回来：Alt+H，或把下面这行改成 false。
  let HIDE_UNDEPLOYED = localStorage.getItem('arti.hideUndeployed') !== '0';
  const UNDEPLOYED = ['Distribution', 'Pipelines', 'Xray', 'Mission Control'];

  let enabled = localStorage.getItem('arti.zh.enabled') !== '0';

  function translateTextNode(node) {
    const raw = node.nodeValue;
    if (!raw) return;
    const text = raw.trim();
    if (!text || text.length > 60) return;
    const hit = DICT[text];
    if (!hit) return;
    const start = raw.indexOf(text);
    node.nodeValue = raw.slice(0, start) + hit + raw.slice(start + text.length);
  }

  function walk(root) {
    if (!root) return;
    if (root.nodeType === Node.TEXT_NODE) {
      const p = root.parentElement;
      if (p && !SKIP_TAGS.has(p.tagName)) translateTextNode(root);
      return;
    }
    if (root.nodeType !== Node.ELEMENT_NODE) return;

    for (const a of ATTRS) {
      const v = root.getAttribute && root.getAttribute(a);
      if (v && DICT[v.trim()]) root.setAttribute(a, DICT[v.trim()]);
    }
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
      acceptNode: (n) => (n.parentElement && SKIP_TAGS.has(n.parentElement.tagName)
        ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT)
    });
    let n;
    while ((n = walker.nextNode())) translateTextNode(n);
  }

  let timer = null;
  function schedule(root) {
    if (!enabled) return;
    clearTimeout(timer);
    timer = setTimeout(() => {
      try {
        walk(root === document ? document.body : root);
        hideUndeployed();
      } catch (e) { /* 忽略单次失败 */ }
    }, 120);
  }

  // 隐藏未部署产品的入口：只认"整段文本完全相等"且是导航形态的元素，避免误伤正文
  function hideUndeployed() {
    if (!HIDE_UNDEPLOYED) return;
    const nodes = document.querySelectorAll('a, button, li, [role="menuitem"], [role="tab"]');
    nodes.forEach((el) => {
      if (el.dataset.zhHidden === '1') return;
      if (el.children.length > 2) return;               // 只管叶子级导航项
      const t = (el.textContent || '').trim();
      if (t.length > 20 || !UNDEPLOYED.includes(t)) return;
      const target = el.closest('li') || el;
      target.style.display = 'none';
      target.dataset.zhHidden = '1';
    });
  }

  function restoreUndeployed() {
    document.querySelectorAll('[data-zh-hidden="1"]').forEach((el) => {
      el.style.display = '';
      delete el.dataset.zhHidden;
    });
  }

  function start() {
    if (!document.body) return;
    schedule(document);
    const mo = new MutationObserver((muts) => {
      if (!enabled) return;
      for (const m of muts) {
        if (m.type === 'childList') {
          m.addedNodes.forEach((n) => { if (n.nodeType === 1) schedule(n); });
        }
      }
    });
    mo.observe(document.body, { childList: true, subtree: true });
    document.body.setAttribute(MARK, '1');
  }

  const obs = new MutationObserver(() => {
    if (document.body) { obs.disconnect(); start(); }
  });
  obs.observe(document.documentElement, { childList: true, subtree: true });

  document.addEventListener('keydown', (e) => {
    if (e.altKey && (e.key === 'j' || e.key === 'J')) {
      enabled = !enabled;
      localStorage.setItem('arti.zh.enabled', enabled ? '1' : '0');
      // 关闭立即恢复：翻译只在 DOM 上改，刷新即回英文
      if (!enabled) location.reload();
      return;
    }
    if (e.altKey && (e.key === 'h' || e.key === 'H')) {
      HIDE_UNDEPLOYED = !HIDE_UNDEPLOYED;
      localStorage.setItem('arti.hideUndeployed', HIDE_UNDEPLOYED ? '1' : '0');
      if (HIDE_UNDEPLOYED) hideUndeployed(); else restoreUndeployed();
    }
  });
})();
