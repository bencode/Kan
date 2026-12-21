import { mount } from "svelte";
import App from "./App.svelte";
import "./style.css";
import { zoomKeys } from "./zoom";

zoomKeys();
mount(App, { target: document.getElementById("app")! });
