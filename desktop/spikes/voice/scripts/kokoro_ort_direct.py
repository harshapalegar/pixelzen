# Same Kokoro model, run straight through ONNX Runtime (no sherpa-onnx), to compare speed.
# Usage: uvx --with onnxruntime --with numpy python -I kokoro_ort_direct.py <model_dir> <threads>
# Tokenizes with the lexicon only (rough, for timing; not for listening).

import sys, time, numpy as np, onnxruntime as ort
d=sys.argv[1]; th=int(sys.argv[2])
so=ort.SessionOptions(); so.intra_op_num_threads=th
m=d+('/model.int8.onnx' if 'int8' in d else '/model.onnx')
s=ort.InferenceSession(m,so,providers=['CPUExecutionProvider'])
print([ (i.name,i.shape,i.type) for i in s.get_inputs()])
voices=np.fromfile(d+'/voices.bin',dtype=np.float32).reshape(-1,510,256)
print('voices',voices.shape)
tok={}
for line in open(d+'/tokens.txt',encoding='utf-8'):
    p=line.rstrip('\n').rsplit(' ',1)
    if len(p)==2: tok[p[0] if p[0] else ' ']=int(p[1])
lex={}
for line in open(d+'/lexicon-us-en.txt',encoding='utf-8'):
    w,*ph=line.split(); lex.setdefault(w,ph)
def ids(text):
    out=[]
    for w in text.lower().replace('.',' .').replace(',',' ,').split():
        if w in tok: out.append(tok[w])
        else: out+= [tok[c] for c in lex.get(w,[]) if c in tok]
        out.append(tok[' '])
    return [0]+out+[0]
names=[i.name for i in s.get_inputs()]
def run(text):
    t=ids(text); style=voices[3][len(t)-2][None,:]
    feed={names[0]:np.array([t],dtype=np.int64), names[1]:style, names[2]:np.array([1.0],dtype=np.float32)}
    if 'int' in str(s.get_inputs()[2].type): feed[names[2]]=np.array([1],dtype=np.int32)
    t0=time.perf_counter(); a=s.run(None,feed)[0]; return (time.perf_counter()-t0)*1000, a.size/24000
run("Hi.")
for text in ["Done.","Got it, opening your calendar.","Done. I moved fourteen pictures into your Pictures folder."]:
    r=[run(text) for _ in range(5)]; ms=sorted(x[0] for x in r)[2]; print(f"{text!r}: {ms:.0f} ms for {r[0][1]:.2f} s audio, RTF {ms/1000/r[0][1]:.2f}")
