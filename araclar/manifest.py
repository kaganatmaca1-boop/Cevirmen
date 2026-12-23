"""Produce an offline model index from immutable Hugging Face snapshots."""
import subprocess,json,hashlib,concurrent.futures,pathlib
def fetch(url):
    return subprocess.check_output(['curl.exe','--retry','2','--max-time','60','-fsSL',url])
def hf(path):
    return json.loads(fetch('https://huggingface.co/api/models/'+path))
def item(entry):
    src,dest,meta,pack=entry
    digest=meta.get('lfs',{}).get('oid')
    if not digest:
        data=fetch(src)
        assert len(data)==meta['size'],src
        digest=hashlib.sha256(data).hexdigest()
    assert len(digest)==64
    return dict(src=src,path=dest,bytes=meta['size'],digest=digest,pack=pack)
items=[]
core='argmaxinc/whisperkit-coreml'
token='openai/whisper-large-v3'
mt='PageEcho/Hy-MT3-1.8B-MLX-4bit'
rev=hf(core)['sha']
for pack in ('turbo','tokens3','hy'):
    repo=core if pack=='turbo' else token if pack=='tokens3' else mt
    sha=rev if repo==core else hf(repo)['sha'] if pack.startswith('tokens') else '9a31fdceabdabf7f4d36a4f7e2f2cf01a4bfe881'
    folder='/openai_whisper-large-v3-v20240930_626MB' if repo==core else ''
    wanted=['config.json','tokenizer_config.json','tokenizer.json']
    if repo==mt: wanted+=['generation_config.json','model.safetensors','chat_template.jinja']
    for meta in hf(repo+'/tree/'+sha+folder+'?recursive=true'):
        f=meta['path']
        if meta['type']!='file' or (repo!=core and f not in wanted): continue
        dest='HyMT3/'+f if repo==mt else 'models/'+repo+'/'+f
        items.append(('https://huggingface.co/'+repo+'/resolve/'+sha+'/'+f,dest,meta,pack))
with concurrent.futures.ThreadPoolExecutor(6) as pool:
    files=list(pool.map(item,items))
for pack in ('turbo','tokens3','hy'):
    selected=[f for f in files if f['pack']==pack]
    print(pack,len(selected),sum(f['bytes'] for f in selected))
    assert len(selected)>=3
pathlib.Path('App/Models.json').write_text(json.dumps(files,indent=2),encoding='utf8')
