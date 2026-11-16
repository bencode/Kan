import { mount } from "svelte";
import Reader from "./Reader.svelte";
import "./pdf.css";

mount(Reader, { target: document.getElementById("app")! });
