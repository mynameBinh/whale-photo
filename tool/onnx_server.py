"""Chạy mô hình ONNX thật cho các bài thử trên máy tính (test/real_models_test.dart).
Mỗi dòng vào là JSON {model, inputs:[{name, shape, file}], out}; dữ liệu là float32 thô."""
import json, sys
import numpy as np
import onnxruntime as ort

root = sys.argv[1]
sessions = {}
for line in sys.stdin:
    q = json.loads(line)
    try:
        s = sessions.get(q["model"])
        if s is None:
            o = ort.SessionOptions(); o.intra_op_num_threads = 4
            s = sessions[q["model"]] = ort.InferenceSession(f'{root}/{q["model"]}.onnx', o, providers=["CPUExecutionProvider"])
        feed = {i["name"]: np.fromfile(i["file"], np.float32).reshape(i["shape"]) for i in q["inputs"]}
        res = s.run(None, feed)
        outs = []
        for k, (m, v) in enumerate(zip(s.get_outputs(), res)):
            f = f'{q["out"]}_{k}.f32'
            v.astype(np.float32).tofile(f)
            outs.append({"name": m.name, "file": f})
        print(json.dumps({"ok": outs}), flush=True)
    except Exception as e:
        print(json.dumps({"error": str(e)}), flush=True)
