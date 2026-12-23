import torch,torch.nn as nn,torch.nn.functional as F,math
from common import *
M=64; W=1/16  # 64 ô, mỗi ô 1/16 log -> ±2
def votes(x):
    """x sRGB Bx3xHxW -> chỉ số ô, trọng số song tuyến, kênh trọng số có sẵn"""
    B,_,H,Wd=x.shape; l=lin(x).clamp(min=1e-4); mx=x.max(1)[0]; mn=x.min(1)[0]
    ok=((.985-mx)/.03).clamp(0,1)*((mn-.03)/.04).clamp(0,1)
    u=(torch.log(l[:,0]/l[:,1])/W+M/2-.5).clamp(0,M-1.001); v=(torch.log(l[:,2]/l[:,1])/W+M/2-.5).clamp(0,M-1.001)
    y=(x*LW).sum(1)
    gx=F.pad((x[:,:,:,1:]-x[:,:,:,:-1]).abs().sum(1),(0,1)); gy=F.pad((x[:,:,1:]-x[:,:,:-1]).abs().sum(1),(0,0,0,1)); e=(gx+gy).clamp(max=.6)
    yy=torch.linspace(0,1,H)[None,:,None].expand(B,H,Wd)
    # độ sáng tương đối trong ảnh: sáng nhất thường là chỗ gần trắng
    q=torch.quantile(y.flatten(1),torch.tensor([.5,.9]),dim=1); hi=((y-q[0][:,None,None])/(q[1]-q[0]+.05)[:,None,None]).clamp(0,1.3)
    ch=torch.stack([ok,ok*hi**2,ok*(1-hi.clamp(max=1)),ok*e,ok*yy],1)
    return u.flatten(1),v.flatten(1),ch
def hist(u,v,ch):
    B,K=ch.shape[:2]; w=ch.flatten(2); iu=u.floor(); iv=v.floor(); fu=(u-iu)[:,None]; fv=(v-iv)[:,None]; i=(iv*M+iu).long()
    h=torch.zeros(B,K,M*M+M+2)
    for d,f in((0,(1-fu)*(1-fv)),(1,fu*(1-fv)),(M,(1-fu)*fv),(M+1,fu*fv)): h=h.scatter_add(2,(i+d)[:,None].expand(B,K,-1),w*f)
    h=h[:,:,:M*M]; return (h/(h.sum(2,keepdim=True)+1e-3)+1e-7).sqrt().view(B,K,M,M)*8
def cb(i,o,s=1): return nn.Sequential(nn.Conv2d(i,o,3,s,1),nn.BatchNorm2d(o),nn.ReLU())
G=(torch.arange(M)+.5-M/2)*W
class HistNet(nn.Module):
    def __init__(s,sem=0,c=(16,32,48,64)):
        super().__init__(); s.K=sem
        if sem: s.sem=nn.Sequential(cb(3,16,2),cb(16,32,2),cb(32,48),cb(48,64,2),cb(64,64),nn.Conv2d(64,sem,1))
        s.a=cb(5+sem+2,c[0]); s.b=cb(c[0],c[1],2); s.c=cb(c[1],c[2],2); s.d=nn.Sequential(cb(c[2],c[3],2),cb(c[3],c[3]))
        s.uc=cb(c[3]+c[2],c[2]); s.ub=cb(c[2]+c[1],c[1]); s.ua=cb(c[1]+c[0],c[0]); s.o=nn.Conv2d(c[0],1,1)
        g=G[None].expand(M,M); s.register_buffer('xy',torch.stack([g,g.t()])[None])
    def forward(s,x):
        u,v,ch=votes(x)
        if s.K:
            m=torch.sigmoid(s.sem((x-.45)/.25)); m=F.interpolate(m,size=x.shape[2:],mode='nearest'); ch=torch.cat([ch,m*ch[:,:1]],1)
        h=torch.cat([hist(u,v,ch),s.xy.expand(len(x),-1,-1,-1)],1)
        up=lambda t:F.interpolate(t,scale_factor=2,mode='nearest')
        a=s.a(h); b=s.b(a); c=s.c(b); d=s.d(c)
        r=s.uc(torch.cat([up(d),c],1)); r=s.ub(torch.cat([up(r),b],1)); r=s.ua(torch.cat([up(r),a],1))
        p=torch.softmax(s.o(r).flatten(1),1); q=s.xy.flatten(2)[0]
        m=p@q.t(); var=(p@(q*q).t()-m*m).sum(1)
        return -m,var   # u,v cần nhân để về trung tính
