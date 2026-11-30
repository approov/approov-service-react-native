const fs = require('fs');
const path = require('path');

const root = path.join(__dirname, '..');

// the only repository whose issues the package may link by owner/repo#number
const OWN_REPO = 'approov/approov-service-react-native';

// gets every file under a directory, or the file itself
function filesUnder(relative) {
  const full = path.join(root, relative);
  if (!fs.statSync(full).isDirectory())
    return [relative];
  return fs.readdirSync(full).flatMap((name) => filesUnder(path.join(relative, name)));
}

describe('issue references', () => {
  it('link only to issues of this repository', () => {
    const files = ['CHANGELOG.md', 'android/consumer-rules.pro', 'android/src', 'ios']
      .flatMap(filesUnder)
      .filter((name) => /\.(md|pro|java|kt|m|h|swift)$/.test(name));
    const others = [];
    for (const name of files) {
      const text = fs.readFileSync(path.join(root, name), 'utf8');
      for (const match of text.matchAll(/\b([\w.-]+\/[\w.-]+)#\d+/g)) {
        if (match[1] !== OWN_REPO)
          others.push(`${name}: ${match[0]}`);
      }
    }
    expect(others).toEqual([]);
  });

  it('do not say who reported a problem in the CHANGELOG', () => {
    const text = fs.readFileSync(path.join(root, 'CHANGELOG.md'), 'utf8');
    expect(text.match(/[^.]*reported by a customer[^.]*/gi) || []).toEqual([]);
  });
});
