const fs = require('fs');
const path = require('path');

const root = path.join(__dirname, '..');

// the guides of the package, and the newest CHANGELOG entry; links in earlier entries stay as they were
const GUIDES = ['README.md', 'ADVANCED.md', 'REFERENCE.md', 'TROUBLESHOOTING.md', 'LOGGING.md',
  'ARCHITECTURE.md', 'SECURITY.md'];

function newestChangelogEntry() {
  const text = fs.readFileSync(path.join(root, 'CHANGELOG.md'), 'utf8');
  const entries = text.split(/^## /m);
  return entries[1];
}

// gets the file part of each relative link in a markdown text
function relativeLinkTargets(text) {
  const targets = [];
  for (const match of text.matchAll(/\]\(([^)\s]+)\)/g)) {
    const target = match[1].split('#')[0];
    if (target !== '' && !/^[a-z]+:/i.test(target))
      targets.push(target);
  }
  return targets;
}

describe('documentation links', () => {
  it('names the guide for advanced options ADVANCED.md', () => {
    expect(fs.existsSync(path.join(root, 'ADVANCED.md'))).toBe(true);
    expect(fs.existsSync(path.join(root, 'USAGE.md'))).toBe(false);
  });

  it('has relative links only to files that exist', () => {
    const texts = GUIDES.filter((name) => fs.existsSync(path.join(root, name)))
      .map((name) => [name, fs.readFileSync(path.join(root, name), 'utf8')]);
    texts.push(['CHANGELOG.md (newest entry)', newestChangelogEntry()]);
    const missing = [];
    for (const [name, text] of texts) {
      for (const target of relativeLinkTargets(text)) {
        if (!fs.existsSync(path.join(root, target)))
          missing.push(`${name} -> ${target}`);
      }
    }
    expect(missing).toEqual([]);
  });
});
