const fs = require('fs');
const path = require('path');

const iosRoot = path.join(__dirname, '..', 'ios');

// gets every header under the iOS sources, which the podspec makes public
function headers(dir) {
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory())
      return headers(full);
    return entry.name.endsWith('.h') ? [full] : [];
  });
}

describe('public iOS headers', () => {
  it('name no test hook', () => {
    const named = headers(iosRoot).filter((file) => /ForTesting/.test(fs.readFileSync(file, 'utf8')))
      .map((file) => path.relative(iosRoot, file));
    expect(named).toEqual([]);
  });
});
