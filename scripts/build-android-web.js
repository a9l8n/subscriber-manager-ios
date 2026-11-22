const fs=require('node:fs');
const path=require('node:path');
const esbuild=require('esbuild');
const root=path.resolve(__dirname,'..');
const source=path.join(root,'public');
const target=path.join(root,'android-web');
fs.mkdirSync(target,{recursive:true});
function copyTree(from,to){
  fs.mkdirSync(to,{recursive:true});
  for(const entry of fs.readdirSync(from,{withFileTypes:true})){
    const src=path.join(from,entry.name),dst=path.join(to,entry.name);
    if(entry.isDirectory())copyTree(src,dst);
    else if(entry.isFile())fs.copyFileSync(src,dst);
  }
}
copyTree(source,target);
const indexPath=path.join(target,'index.html');
let html=fs.readFileSync(indexPath,'utf8');
const tag='<script src="/drive-sync.js" defer></script>';
if(!html.includes(tag))throw new Error('Could not find drive-sync.js script tag in public/index.html');
for(const file of ['local-api.js','icloud-sync.js','device-notifications.js']){
  const script=`<script src="/${file}" defer></script>`;
  if(!html.includes(script))html=html.replace(tag,script+tag);
}
fs.writeFileSync(indexPath,html,'utf8');
esbuild.buildSync({entryPoints:[path.join(source,'local-api-source.js')],bundle:true,platform:'browser',format:'iife',target:['es2020'],outfile:path.join(target,'local-api.js'),minify:true});
esbuild.buildSync({entryPoints:[path.join(source,'local-notifications-bridge.js')],bundle:true,platform:'browser',format:'iife',target:['es2020'],outfile:path.join(target,'device-notifications.js'),minify:true});
html=fs.readFileSync(indexPath,'utf8');
fs.writeFileSync(indexPath,html,'utf8');
console.log('Offline mobile assets prepared in android-web.');
