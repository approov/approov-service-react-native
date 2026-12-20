const fs = require('fs');
const path = require('path');

const root = path.join(__dirname, '..');

// gets the class method declarations of a header, in one line each
function classMethods(file) {
  const source = fs.readFileSync(path.join(root, file), 'utf8');
  return (source.match(/^\+ \([^;]*;/gm) || []).map((method) => method.replace(/\s+/g, ' '));
}

describe('SwiftPM ApproovServiceInterface', () => {
  it('declares methods that ApproovService.h declares too', () => {
    const declared = classMethods('spm/ApproovServiceInterface/include/ApproovServiceInterface.h');
    expect(declared).not.toEqual([]);
    expect(classMethods('ios/ApproovService.h')).toEqual(expect.arrayContaining(declared));
  });
});
