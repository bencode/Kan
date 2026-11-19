// A session file read as it grows: its last part first, then only what was
// added, through Kan's file reading (kan://<id>/_kan/fetch, with Range).

/** Where to start in a large file: about this much before its end. */
const TAIL = 768 * 1024;

export type Follower = {
  /** New whole lines since the last read; null when the file is missing. */
  read(): Promise<string[] | null>;
  /** Whether the start of the file was left out. */
  readonly clipped: boolean;
};

/** `paths`: where the file may be; the first that is there is followed. */
export function follow(paths: string[]): Follower {
  const urlOf = (path: string) => `./_kan/fetch?url=${encodeURIComponent("file://" + path)}`;
  let path = paths[0];
  let url = urlOf(path);
  let offset = -1;
  let rest = "";
  let clipped = false;
  const decoder = new TextDecoder();

  /** The size of the first of `paths` that is there, which is then the one
   * followed; null while none is. */
  async function size(): Promise<number | null> {
    for (const candidate of paths) {
      // A range past any end answers 416 with "bytes */<size>".
      const response = await fetch(urlOf(candidate), { headers: { Range: `bytes=${Number.MAX_SAFE_INTEGER}-` } });
      if (response.status === 404) continue;
      const total = response.headers.get("Content-Range")?.match(/\/(\d+)$/)?.[1];
      if (total === undefined) continue;
      path = candidate;
      url = urlOf(candidate);
      return Number(total);
    }
    return null;
  }

  return {
    get clipped() { return clipped; },
    async read() {
      if (offset < 0) {
        const total = await size();
        if (total === null) return null;
        offset = Math.max(0, total - TAIL);
        clipped = offset > 0;
      }
      const response = await fetch(url, { headers: { Range: `bytes=${offset}-` } });
      if (response.status === 416) return [];
      if (response.status === 404) return null;
      if (!response.ok) throw new Error(`${path}: ${response.status} ${await response.text()}`);
      const bytes = new Uint8Array(await response.arrayBuffer());
      // Started inside a large file: the first line is a part, which does
      // not parse and is left out.
      offset += bytes.length;
      const chunk = rest + decoder.decode(bytes, { stream: true });
      const lines = chunk.split("\n");
      rest = lines.pop() ?? "";
      return lines;
    },
  };
}
