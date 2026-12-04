'use strict';
// عند بناء نسخة ويندوز من ماك/لينكس (بدون wine): نضع أيقونة البرنامج ومعلومات الإصدار داخل الـ exe
// بمكتبة resedit (JavaScript خالص). على ويندوز يتولاها electron-builder نفسه.
const fs = require('node:fs');
const path = require('node:path');

exports.default = async function afterPack(ctx) {
  if (ctx.electronPlatformName !== 'win32' || process.platform === 'win32') return;
  const ResEdit = require('resedit');
  const name = ctx.packager.appInfo.productFilename;
  const exePath = path.join(ctx.appOutDir, `${name}.exe`);
  const exe = ResEdit.NtExecutable.from(fs.readFileSync(exePath), { ignoreCert: true });
  const res = ResEdit.NtExecutableResource.from(exe);
  const ico = ResEdit.Data.IconFile.from(fs.readFileSync(path.join(ctx.packager.projectDir, 'build', 'icon.ico')));
  const groups = ResEdit.Resource.IconGroupEntry.fromEntries(res.entries);
  const gid = groups.length ? groups[0].id : 1;
  const glang = groups.length ? groups[0].lang : 1033;
  ResEdit.Resource.IconGroupEntry.replaceIconsForResource(res.entries, gid, glang, ico.icons.map((i) => i.data));
  const vis = ResEdit.Resource.VersionInfo.fromEntries(res.entries);
  const vi = vis.length ? vis[0] : ResEdit.Resource.VersionInfo.createEmpty();
  const ver = ctx.packager.appInfo.version.split('.').map((x) => parseInt(x, 10) || 0);
  while (ver.length < 4) ver.push(0);
  vi.setFileVersion(ver[0], ver[1], ver[2], ver[3], 1033);
  vi.setProductVersion(ver[0], ver[1], ver[2], ver[3], 1033);
  const langs = vi.getAllLanguagesForStringValues();
  const targets = langs.length ? langs : [{ lang: 1033, codepage: 1200 }];
  for (const l of targets) {
    vi.setStringValues(l, {
      ProductName: 'MILANO Connect Gateway', FileDescription: 'MILANO Connect Gateway', CompanyName: 'MILANO',
      LegalCopyright: 'MILANO', InternalName: name, OriginalFilename: `${name}.exe`,
      FileVersion: ctx.packager.appInfo.version, ProductVersion: ctx.packager.appInfo.version,
    });
  }
  vi.outputToResourceEntries(res.entries);
  res.outputResource(exe);
  fs.writeFileSync(exePath, Buffer.from(exe.generate()));
  console.log(`afterPack: icon + version ${ctx.packager.appInfo.version} written into ${name}.exe (resedit)`);
};
