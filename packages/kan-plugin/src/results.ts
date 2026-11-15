import type {
  AppInfo, Graph, Group, PageText, PanelState, PanelToggled, PluginInfo, Tab, TimeReport, Visit,
} from "./types.js";

/** Result types by command; commands not listed return unknown. */
export interface Results {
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
  "panel.open": PanelState;
  "panel.close": PanelState;
  "panel.toggle": PanelToggled;
}
