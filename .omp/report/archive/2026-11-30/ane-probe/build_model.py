import pickle, sys, warnings
warnings.filterwarnings('ignore')
import numpy as np
import coremltools as ct
from coremltools.models import datatypes, MLModel
from coremltools.models.neural_network import NeuralNetworkBuilder
from coremltools.proto import FeatureTypes_pb2 as ft

p = '/tmp/CuNNy/pretrained/4x16-NVL.pickle'
d = pickle.load(open(p, 'rb'))
in_h, in_w = 1080, 1920
out_h, out_w = in_h * 2, in_w * 2

input_features = [('input', datatypes.Array(1, 3, in_h, in_w))]
output_features = [('output', datatypes.Array(1, 3, out_h, out_w))]
b = NeuralNetworkBuilder(input_features, output_features, mode=None,
                         disable_rank5_shape_mapping=True)

def conv(name, W, bias, inp, outp):
    # CuNNy stores OIHW; Core ML wants OHWI.
    w = np.transpose(W, (0, 2, 3, 1)).astype(np.float32)
    if bias is None:
        bias = np.zeros((W.shape[0],), dtype=np.float32)
    b.add_convolution(name=name, kernel_channels=W.shape[1], output_channels=W.shape[0],
                      height=3, width=3, stride_height=1, stride_width=1,
                      border_mode='same', groups=1, W=w,
                      b=bias.astype(np.float32), has_bias=True,
                      input_name=inp, output_name=outp)

def relu(name, inp, outp):
    b.add_activation(name=name, non_linearity='RELU', input_name=inp, output_name=outp)

conv('cin', d['cin.weight'], d['cin.bias'], 'input', 'c0_pre')
relu('c0_relu', 'c0_pre', 'c0')
prev = 'c0'
for i, key in enumerate(['conv.0.weight', 'conv.1.weight', 'conv.2.weight', 'conv.3.weight']):
    conv(f'conv{i}', d[key], None, prev, f'c{i+1}_pre')
    relu(f'conv{i}_relu', f'c{i+1}_pre', f'c{i+1}')
    prev = f'c{i+1}'
conv('cout', d['cout.weight'], d['cout.bias'], prev, 'residual_ch')
b.add_reorganize_data(name='pixel_shuffle', mode='DEPTH_TO_SPACE', block_size=2,
                      input_name='residual_ch', output_name='residual')
b.add_upsample(name='bilinear2x', scaling_factor_h=2, scaling_factor_w=2,
               input_name='input', output_name='bilinear', mode='BILINEAR')
b.add_elementwise(name='add_residual', input_names=['residual', 'bilinear'],
                  output_name='output', mode='ADD')

for f in b.spec.description.input: f.type.multiArrayType.dataType = ft.ArrayFeatureType.FLOAT16
for f in b.spec.description.output: f.type.multiArrayType.dataType = ft.ArrayFeatureType.FLOAT16
b.spec.specificationVersion = 7
m = MLModel(b.spec)
m.save('/tmp/ane-probe/CuNNy4x16.mlmodel')
print('saved', m)
