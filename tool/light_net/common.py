import torch,torch.nn as nn,torch.nn.functional as F,math
N=96
def lin(v): return torch.where(v<=.04045,v/12.92,((v.clamp(min=0)+.055)/1.055)**2.4)
def gam(v): return torch.where(v<=.0031308,v*12.92,1.055*v.clamp(min=1e-8)**(1/2.4)-.055)
def gains(t,n):
    "hệ số của app: t=temp/4000, n=tint/100"
    g=torch.stack([(1+t)**2.2,(1-.25*n)**2.2,(1-t)**2.2],1); y=.2126*g[:,0]+.7152*g[:,1]+.0722*g[:,2]
    return g/y[:,None]
def uv(g): return torch.stack([torch.log(g[:,0]/g[:,1]),torch.log(g[:,2]/g[:,1])],1)
def from_uv(p):
    g=torch.stack([p[:,0].exp(),torch.ones(len(p)),p[:,1].exp()],1); y=.2126*g[:,0]+.7152*g[:,1]+.0722*g[:,2]
    return g/y[:,None]
def ang(a,b):
    return torch.rad2deg(torch.acos((F.normalize(a,dim=1)*F.normalize(b,dim=1)).sum(1).clamp(-1,1)))
class Net(nn.Module):
    def __init__(s,c=(24,32,64,96,96)):
        super().__init__()
        L=[];i=3
        for k,o in enumerate(c):
            L+=[nn.Conv2d(i,o,3,2 if k<4 else 1,1),nn.BatchNorm2d(o),nn.ReLU()]; i=o
            if k in(1,2): L+=[nn.Conv2d(o,o,3,1,1),nn.BatchNorm2d(o),nn.ReLU()]
        s.body=nn.Sequential(*L); s.drop=nn.Dropout2d(.15); s.head=nn.Conv2d(i,6,1)
    def forward(s,x):
        # x: sRGB 0..1
        h=s.head(s.drop(s.body((x-.45)/.25))); w=F.softplus(h[:,5:6])+1e-4
        p=(h[:,:5]*w).sum((2,3))/w.sum((2,3))
        return p,h

LW=torch.tensor([.2126,.7152,.0722])[None,:,None,None]
def apply(x,p,keep=True):
    "như app: cân trắng + phơi sáng (tuyến tính) -> tương phản -> độ đậm. p = [u,v,ev(log2),log k,log s]"
    g=from_uv(p); l=lin(x); e=2**p[:,2][:,None,None,None]; y=l*g[:,:,None,None]*e
    if keep:
        w=((x.min(1,keepdim=True)[0]-.9)/.085).clamp(0,1); w=w*w*(3-2*w); y=y*(1-w)+l*e*w
    z=gam(y).clamp(0,1); z=(.5+(z-.5)*p[:,3].exp()[:,None,None,None]).clamp(0,1)
    Y=(z*LW).sum(1,keepdim=True); return (Y+(z-Y)*p[:,4].exp()[:,None,None,None]).clamp(0,1)
def degrade(x,p,exkeep=None):
    "ngược của apply"
    Y=(x*LW).sum(1,keepdim=True); z=Y+(x-Y)*(-p[:,4]).exp()[:,None,None,None]
    z=(.5+(z-.5)*(-p[:,3]).exp()[:,None,None,None]).clamp(0,1)
    l=lin(z); y=l/(from_uv(p)*2**p[:,2][:,None])[:,:,None,None]
    if exkeep is not None:
        w=((x.min(1,keepdim=True)[0]-.93)/.06).clamp(0,1)*exkeep[:,None,None,None]; y=y*(1-w)+w*torch.maximum(y.max(1,keepdim=True)[0].expand_as(y),l*.9)
    return gam(y).clamp(0,1)
