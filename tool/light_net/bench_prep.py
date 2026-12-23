# 160 ảnh ngoài tập học, cỡ lớn, ám màu ngẫu nhiên -> PNG + thông số thật
import zipfile,cv2,numpy as np,json,torch,sys
from common import *
torch.set_num_threads(2)
names=open('names.txt').read().split('\n'); perm=np.random.RandomState(0).permutation(len(names))[:160]
z=zipfile.ZipFile('val2017.zip'); g=torch.Generator().manual_seed(3); J=[]
for k,i in enumerate(perm):
    im=cv2.imdecode(np.frombuffer(z.read(names[i]),np.uint8),1)[:,:,::-1].copy()
    x=torch.from_numpy(im).permute(2,0,1)[None].float()/255
    t=(torch.randn(1,generator=g)*.13).clamp(-.33,.33); m=(torch.randn(1,generator=g)*.17-.25*t).clamp(-.45,.45); e=(torch.randn(1,generator=g)*.5).clamp(-1.2,1.2)
    p=torch.cat([uv(gains(t,m)),e[:,None],torch.zeros(1,2)],1)
    y=degrade(x,p,torch.ones(1)); a=(y[0].permute(1,2,0).numpy()*255+.5).astype(np.uint8)
    cv2.imwrite(f'bench/{k:03d}_goc.png',im[:,:,::-1]); cv2.imwrite(f'bench/{k:03d}_am.png',a[:,:,::-1])
    J.append(dict(uv=p[0,:2].tolist(),ev=e.item()))
json.dump(J,open('bench/truth.json','w'))
