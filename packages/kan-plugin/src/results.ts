import type {
  ActionToggled, AppInfo, AppStatus, Download, Graph, Group, PageText, PanelState, PanelToggled, PluginInfo, Resource, Statement, Tab, TimeReport, Visit,
  BrowserWindow,
} from "./types.js";

/** Result types by command; commands not listed return unknown. */
export type Results = {
  "app.info": AppInfo;
  "app.status": AppStatus;
  "app.plugins": { directory: string; plugins: PluginInfo[] };
  "tab.list": Tab[];
  "tab.open": Tab;
  "tab.show": Tab;
  "group.list": Group[];
  "page.text": PageText;
  "download.list": Download[];
  "history.search": Visit[];
  "history.graph": Graph;
  "history.time": TimeReport;
  "history.resources": Resource[];
  "statement.add": Statement;
  "statement.list": Statement[];
  "statement.update": Statement;
  "statement.delete": { deleted: number };
  "panel.open": PanelState;
  "panel.close": PanelState;
  "panel.toggle": PanelToggled;
  "action.toggle": ActionToggled;
  "action.busy": { busy: boolean };
  "plugin.skill": string;
  "window.list": BrowserWindow[];
  "window.new": BrowserWindow;
  "window.show": BrowserWindow;
};
