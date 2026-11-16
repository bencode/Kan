# Auto Group

A Kan plugin with only a background. Whenever an ungrouped tab's title changes (a page loaded, or a page renaming itself), the tab goes into the existing group it clearly belongs to, judged from the group's other tabs; when unsure, it stays where it is. It never creates groups.

- **By address first:** the group whose tabs share the longest leading path with the page, if no other group shares as much and the page reaches as deep as that group's tabs agree (`github.com/<owner>/<repo>`; for local files, the project's folder, never just the home folder). A host alone decides nothing: a group with two GitHub pages does not get every GitHub page.
- **Then by words.** Words of the title are matched against each group's name (counted twice) and its tabs' titles; CJK text is split into character pairs. Words in many groups weigh little. The best group needs at least two matching words, a score of at least 3, and twice the runner-up's score.
- **Leaves alone:**
  - tabs already in a group;
  - tabs whose group you changed yourself (`groupedBy: "human"`, kept by Kan);
  - pages other than `http(s)` and local files.

What it does is recorded as `plugin:auto-group`.

It is off by default. To turn it on, add it to `config.json`:

```json
{ "plugins": { "enabled": ["auto-group"] } }
```

```sh
npm install
npm run build    # compile src/ to dist/, run the tests, copy manifest.json
```
