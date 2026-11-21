const fs = require('node:fs');
const path = require('node:path');
const esbuild = require('esbuild');

const root = path.resolve(__dirname, '..');
const source = path.join(root, 'public');
const target = path.join(root, 'release', 'web-pwa');
const iconSource = path.join(root, 'android', 'app', 'src', 'main', 'res', 'mipmap-xxxhdpi', 'ic_launcher.png');

function copyTree(from, to) {
  fs.mkdirSync(to, { recursive: true });
  for (const entry of fs.readdirSync(from, { withFileTypes: true })) {
    const src = path.join(from, entry.name);
    const dst = path.join(to, entry.name);
    if (entry.isDirectory()) copyTree(src, dst);
    else if (entry.isFile()) fs.copyFileSync(src, dst);
  }
}

fs.rmSync(target, { recursive: true, force: true });
copyTree(source, target);
const icons = path.join(target, 'icons');
fs.mkdirSync(icons, { recursive: true });
if (!fs.existsSync(iconSource)) throw new Error(`App icon not found: ${iconSource}`);
fs.copyFileSync(iconSource, path.join(icons, 'icon-192.png'));
fs.copyFileSync(iconSource, path.join(icons, 'apple-touch-icon.png'));

esbuild.buildSync({
  entryPoints: [path.join(source, 'local-api-source.js')],
  bundle: true,
  platform: 'browser',
  format: 'iife',
  target: ['es2020'],
  outfile: path.join(target, 'local-api.js'),
  minify: true
});

const indexPath = path.join(target, 'index.html');
let html = fs.readFileSync(indexPath, 'utf8');
html = html.replace('<meta name="theme-color" content="#f7f8fc">', '<meta name="theme-color" content="#f7f8fc"><meta name="apple-mobile-web-app-capable" content="yes"><meta name="apple-mobile-web-app-title" content="المشتركين"><link rel="manifest" href="/manifest.webmanifest"><link rel="apple-touch-icon" href="/icons/apple-touch-icon.png">');
html = html.replace('<script src="/app.js" defer></script>', '<script src="/local-api.js" defer></script><script src="/drive-sync.js" defer></script><script src="/app.js" defer></script><script src="/pwa-register.js" defer></script>');
if (!html.includes('/local-api.js') || !html.includes('/drive-sync.js') || !html.includes('/pwa-register.js')) throw new Error('Could not prepare PWA script tags');
fs.writeFileSync(indexPath, html, 'utf8');

console.log(`Web PWA prepared in ${path.relative(root, target)}. Deploy the contents of that folder to an HTTPS static host.`);
