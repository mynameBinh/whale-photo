import numpy as np,time,sys
from tint_net import *
D='.'; mins=float(sys.argv[1]); out=sys.argv[2]; torch.set_num_threads(int(sys.argv[3])); torch.manual_seed(1)
X=torch.from_numpy(np.load('imgs.npy')).permute(0,3,1,2).contiguous(); n=len(X); perm=torch.from_numpy(np.random.RandomState(0).permutation(n)); val=perm[:500]; tr=perm[500:]
R=96
def aug(x):
    B=len(x); x=x.float()/255; s=torch.empty(B).uniform_(.45,1)**.5; a=torch.empty(B).uniform_(.85,1.18); sx=(s*a).clamp(max=1); sy=(s/a).clamp(max=1)
    th=torch.zeros(B,2,3); th[:,0,0]=sx*((torch.rand(B)<.5).float()*2-1); th[:,1,1]=sy; th[:,0,2]=(1-sx)*(torch.rand(B)*2-1); th[:,1,2]=(1-sy)*(torch.rand(B)*2-1)
    return F.grid_sample(x,F.affine_grid(th,(B,3,R,R),align_corners=False),align_corners=False)
def rnd(B,g=None):
    r=lambda:torch.randn(B,generator=g)
    big=torch.rand(B,generator=g)<.8
    t=torch.where(big,r()*.03,r()*.005); m=torch.where(big,r()*.05,r()*.01); k=(torch.rand(B,generator=g)<.8).float()
    return torch.cat([uv(gains(t,m)),(k*r()*.55).clamp(-1.6,1.6)[:,None],(k*r()*.13).clamp(-.35,.35)[:,None],(k*r()*.2).clamp(-.6,.6)[:,None]],1)
net=Net(); print('tham số',sum(p.numel() for p in net.parameters()))
g=torch.Generator().manual_seed(7); V=F.interpolate(X[val].float()/255,size=(R,R),mode='area'); vp=rnd(500,g); Vc=degrade(V,vp); one=torch.ones(1,3)
def ev(m):
    m.eval()
    with torch.no_grad():
        def res(x):
            tot=torch.zeros(len(x),5); cur=x
            for it in range(2):
                p=m(cur)[0].clone(); p[:,:2]=0; tot=tot+p; cur=apply(x,tot)
            return tot
        a=res(Vc); b=res(V)
    m.train(); return (a-vp).abs()[:,2:].mean(0),b[:,2:].abs().mean(0)
print('không sửa: ev %.3f k %.3f s %.3f'%tuple(vp.abs()[:,2:].mean(0)))
opt=torch.optim.AdamW(net.parameters(),3e-3,weight_decay=1e-3); B=64; t0=time.time(); step=0; ep=0; last=0; ema=None; run=0
while True:
    p=tr[torch.randperm(len(tr))]
    for i in range(0,len(p)-B,B):
        f=min(1,(time.time()-t0)/60/mins)
        for gr in opt.param_groups: gr['lr']=3e-3*min(1,(step+1)/100)*(.5+.5*math.cos(math.pi*f))+1e-5
        x=aug(X[p[i:i+B]]); y=rnd(B); xc=degrade(x,y,(torch.rand(B)<.5).float())
        o,_=net(xc); d=o-y; loss=(d[:,2]**2+1e-2).sqrt().mean()+(d[:,3]**2+1e-3).sqrt().mean()+.6*(d[:,4]**2+1e-3).sqrt().mean()
        opt.zero_grad(); loss.backward(); torch.nn.utils.clip_grad_norm_(net.parameters(),1.); opt.step(); step+=1; run=.95*run+.05*loss.item()
        with torch.no_grad():
            sd=net.state_dict(); dc=min(.997,(step+1)/(step+10))
            if ema is None: ema={k:v.clone().float() for k,v in sd.items()}
            else:
                for k,v in sd.items(): ema[k].mul_(dc).add_(v.float(),alpha=1-dc)
        if f>=1: break
    ep+=1
    if f>=1 or time.time()-last>25:
        last=time.time(); m2=Net(); m2.load_state_dict({k:v.to(net.state_dict()[k].dtype) for k,v in ema.items()}); a,b=ev(m2)
        print(f'{(last-t0)/60:.1f}ph bước {step} loss {run:.3f} | sai ev %.3f k %.3f s %.3f | ảnh gốc bị đổi ev %.3f k %.3f s %.3f'%(*a,*b),flush=True)
    if f>=1: break
torch.save(m2.state_dict(),out)
