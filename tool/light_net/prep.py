# giải nén từng ảnh trong zip -> khối 160x160 (co dãn vuông), bỏ ảnh đen trắng
import zipfile,cv2,numpy as np,sys
from concurrent.futures import ThreadPoolExecutor
z=zipfile.ZipFile(sys.argv[1]); names=sorted(n for n in z.namelist() if n.endswith('.jpg'))
raw=[z.read(n) for n in names]
def f(b):
    im=cv2.imdecode(np.frombuffer(b,np.uint8),1)
    if im is None: return None
    im=cv2.resize(im,(160,160),interpolation=cv2.INTER_AREA)[:,:,::-1]
    if (im.max(2).astype(int)-im.min(2)).mean()<4: return None
    return im
with ThreadPoolExecutor(8) as ex: out=list(ex.map(f,raw))
keep=[i for i,o in enumerate(out) if o is not None]
np.save(sys.argv[2]+'/imgs.npy',np.stack([out[i] for i in keep])); open(sys.argv[2]+'/names.txt','w').write('\n'.join(names[i] for i in keep))
print(len(names),len(keep))
