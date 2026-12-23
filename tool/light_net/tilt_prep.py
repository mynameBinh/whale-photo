import cv2,numpy as np,json,math
r=np.random.RandomState(5); J=[]
for k in range(160):
    im=cv2.imread(f'bench/{k:03d}_goc.png'); h,w=im.shape[:2]; a=float(r.uniform(1.5,9)*r.choice([-1,1])); 
    R=cv2.warpAffine(im,cv2.getRotationMatrix2D((w/2,h/2),a,1),(w,h),flags=cv2.INTER_CUBIC)
    t=math.radians(abs(a)); s=min(w/(w*math.cos(t)+h*math.sin(t)),h/(w*math.sin(t)+h*math.cos(t))); cw,ch=int(w*s)-4,int(h*s)-4
    f=lambda i:i[(h-ch)//2:(h-ch)//2+ch,(w-cw)//2:(w-cw)//2+cw]
    cv2.imwrite(f'bench/{k:03d}_xoay.png',f(R)); J.append(a)
json.dump(J,open('bench/tilt.json','w'))
