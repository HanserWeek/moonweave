// Cutting a release is a step in the repository, not a thing someone remembers
// to do by hand in a browser.
//
// The notes live next to the code that earned them: docs/release-notes/<tag>.md.
// Pushing the tag publishes them, and the same file is what the changelog links
// to, so the two cannot drift.

const { readFileSync, existsSync } = await import("node:fs");

const tag = process.env.TAG;
const token = process.env.GITHUB_TOKEN;
const repo = process.env.GITHUB_REPOSITORY;

if (!tag || !token || !repo) {
  console.error("missing TAG / GITHUB_TOKEN / GITHUB_REPOSITORY");
  process.exit(1);
}

const notesPath = `docs/release-notes/${tag}.md`;
if (!existsSync(notesPath)) {
  console.error(`no release notes at ${notesPath} - every tag must ship its notes`);
  process.exit(1);
}

const body = readFileSync(notesPath, "utf8");
// The first line is the title: "## 0.8.0 - rich text marks".
const firstLine = body.split("\n").find((l) => l.startsWith("## ")) ?? "";
const title = firstLine.replace(/^##\s*/, "").trim() || `MoonWeave ${tag}`;

const response = await fetch(`https://api.github.com/repos/${repo}/releases`, {
  method: "POST",
  headers: {
    authorization: `Bearer ${token}`,
    accept: "application/vnd.github+json",
    "content-type": "application/json",
    "user-agent": "moonweave-release",
  },
  body: JSON.stringify({
    tag_name: tag,
    name: title,
    body,
    draft: false,
    prerelease: false,
  }),
});

const text = await response.text();
if (!response.ok) {
  console.error(`release failed: ${response.status}\n${text}`);
  process.exit(1);
}
const release = JSON.parse(text);
console.log(`released ${release.tag_name}: ${release.html_url}`);
