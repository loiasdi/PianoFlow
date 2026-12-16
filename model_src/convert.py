import sys, hashlib, torch, numpy as np
from pathlib import Path
from piano_transcription_inference.models import Note_pedal

path = Path(sys.argv[1])
dest = Path(sys.argv[2])
torch.set_num_threads(4)
assert (
    hashlib.sha256(path.read_bytes()).hexdigest()
    == "c3fa9730725bf4a762f1c14bc80cd5986eacda01b026f5a4a2525cd607876141"
)
net = Note_pedal(100, 88)
net.load_state_dict(
    torch.load(path, map_location="cpu", weights_only=True)["model"], strict=True
)
net.eval()
x = torch.randn(1, 160000) * 0.04
with torch.no_grad():
    pred = net(x)
    keys = list(pred)
    torch.onnx.export(
        net,
        (x,),
        str(dest),
        input_names=["audio"],
        output_names=keys,
        opset_version=17,
        dynamo=False,
    )
import onnxruntime as rt

opt = rt.SessionOptions()
opt.intra_op_num_threads = 4
run = rt.InferenceSession(str(dest), opt, providers=["CPUExecutionProvider"])
out = run.run(None, {"audio": x.numpy()})
for k, v in zip(keys, out):
    err = np.abs(v - pred[k].numpy())
    print(k, err.max(), err.mean())
    assert err.mean() < 0.0001
