# net_look.pt + net_tint.pt -> light_net.bin
import torch,struct,numpy as np,sys,os
from tint_net import *
look=Net(); look.load_state_dict(torch.load(sys.argv[1])); look.eval()
sd=torch.load(sys.argv[2]); K=sd['sem.5.weight'].shape[0]; hn=HistNet(K); hn.load_state_dict(sd); hn.eval()
def fold(c,b):
    s=b.weight/torch.sqrt(b.running_var+b.eps); return (c.weight*s[:,None,None,None],b.bias+(c.bias-b.running_mean)*s,c.stride[0])
def seq(ms):
    L=[]; ms=[m for m in ms if not isinstance(m,(nn.ReLU,nn.Sequential,nn.Dropout2d))]
    i=0
    while i<len(ms):
        if i+1<len(ms) and isinstance(ms[i+1],nn.BatchNorm2d): L.append(fold(ms[i],ms[i+1])); i+=2
        else: L.append((ms[i].weight,ms[i].bias,1)); i+=1
    return L
P=[seq(hn.sem.modules()),sum([seq(m.modules()) for m in(hn.a,hn.b,hn.c,hn.d,hn.uc,hn.ub,hn.ua)],[])+[(hn.o.weight,hn.o.bias,1)],seq(look.body.modules())+[(look.head.weight,look.head.bias,1)]]
f=open(sys.argv[3],'wb'); f.write(b'WLN2'+struct.pack('<iii',*map(len,P)))
for w,b,s in sum(P,[]):
    w=w.detach().numpy(); sc=np.maximum(np.abs(w).reshape(len(w),-1).max(1),1e-12)/32767
    f.write(struct.pack('<iiii',w.shape[1],w.shape[0],w.shape[2],s)); f.write(sc.astype('<f4').tobytes()); f.write(np.round(w/sc[:,None,None,None]).astype('<i2').tobytes()); f.write(b.detach().numpy().astype('<f4').tobytes())
f.close(); print([len(p) for p in P],os.path.getsize(sys.argv[3]))
