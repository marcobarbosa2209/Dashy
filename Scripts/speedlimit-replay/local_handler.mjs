
import {createRequire} from 'node:module';
import {KEY, TOKEN} from './lib.mjs';
const require = createRequire(import.meta.url);
export function load(path){ process.env.HERE_API_KEY=KEY; process.env.DASHY_APP_TOKEN=TOKEN; delete require.cache[require.resolve(path)]; return require(path); }
export async function call(handler, query, ip='10.0.0.'+Math.floor(Math.random()*250)){
  return await new Promise(resolve=>{ const res={ code:200, headers:{}, setHeader(k,v){this.headers[k]=v}, status(c){this.code=c; return this}, json(b){ resolve({status:this.code, body:b}); } };
    handler({query, headers:{'x-dashy-token':TOKEN,'x-forwarded-for':ip}}, res); });
}
