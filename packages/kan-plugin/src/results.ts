import type {
  AppInfo, Graph, Group, PageText, PanelState, PanelToggled, PluginInfo, Resource, Tab, TimeReport, Visit, BrowserWindow,
} from "./types.js";

/** Result types by command; commands not listed return unknown. */
export type Results = {
  "app.info": AppInfo;
  "app.plugins": { directory: string; plugins: PluginInfo[] };
  "tab.list": Tab[];
  "tab.open": Tab;
  "tab.show": Tab;
  "group.list": Group[];
  "page.text": PageText;
  "history.search": Visit[];
  "history.graph": Graph;
  "history.time": TimeReport;
  "history.resources": Resource[];
  "panel.open": PanelState;
  "panel.close": PanelState;
  "panel.toggle": PanelToggled;
  "window.list": BrowserWindow[];
  "window.new": BrowserWindow;
  "window.show": BrowserWindow;
};
