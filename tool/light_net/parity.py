# sinh ảnh vào cỡ đúng 80x80 / 96x96 và đáp án của bản Python
import sys,json,cv2
from tint_net import *
torch.set_num_threads(2); d=sys.argv[3]; look=Net(); look.load_state_dict(torch.load(sys.argv[1])); look.eval(); sd=torch.load(sys.argv[2]); hn=HistNet(sd['sem.5.weight'].shape[0]); hn.load_state_dict(sd); hn.eval(); R=[]
def skip(x):
    x=(x*255).round(); w=((x.max(1,keepdim=True)[0]<252)&(x.min(1,keepdim=True)[0]<243)).float(); x=x/255; a=F.avg_pool2d(x*w,6); b=F.avg_pool2d(w,6)
    return torch.where(b>.2001,a/b.clamp(min=1e-3),torch.ones_like(a))
for i in range(6):
    im=cv2.resize(cv2.imread(f'bench/{i:03d}_am.png'),(480,480),interpolation=cv2.INTER_AREA); cv2.imwrite(f'{d}/p{i}.png',im)
    f=lambda n:F.avg_pool2d(torch.from_numpy(im[:,:,::-1].copy()).permute(2,0,1)[None].float()/255,480//n)
    with torch.no_grad():
        m,var=hn(skip(f(480))); t=torch.cat([m,torch.zeros(1,3)],1); x=f(96)
        for _ in range(2): p=look(apply(x,t))[0].clone(); p[:,:2]=0; t=t+p
    R.append(t[0].tolist()+[var.clamp(min=0).sqrt().item()])
json.dump(R,open(d+'/parity.json','w'))
