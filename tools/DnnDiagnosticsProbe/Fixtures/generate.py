"""Apache-2.0 synthetic ONNX diagnostic fixtures; Python standard library only."""
import argparse,base64,hashlib,json,struct
from pathlib import Path

def varint(n):
 n &= (1<<64)-1
 b=bytearray()
 while n>127:b.append((n&127)|128);n>>=7
 return bytes(b)+bytes([n])
def integer(n,v):return varint(n<<3)+varint(v)
def data(n,v):
 if isinstance(v,str):v=v.encode()
 return varint((n<<3)|2)+varint(len(v))+v
def value(name,dtype,shape):
 dims=b''.join(data(1,integer(1,d)) for d in (shape or []))
 return data(1,name)+data(2,data(1,integer(1,dtype)+(data(2,dims) if shape is not None else b'')))
def tensor(name,dtype,values,shape):
 raw=struct.pack('<' + ('f' if dtype==1 else 'b' if dtype==3 else 'B')*len(values),*values)
 return b''.join(integer(1,d) for d in shape)+integer(2,dtype)+data(8,name)+data(9,raw)
def node(op,inputs,outputs,name,axis=None,domain=''):
 b=b''.join(data(1,n) for n in inputs)+b''.join(data(2,n) for n in outputs)+data(3,name)+data(4,op)
 if axis is not None:b+=data(5,data(1,'axis')+integer(3,axis)+integer(20,2))
 if domain:b+=data(7,domain)
 return b
def model(kind,scales=None,zeros=None,axis=None,omit_zero=False,zero_dtype=2,scale_shape=None,external_scale=False,tensor_attribute=False,duplicate_input=False,unknown_rank=False,ambiguous_scale=False,opset=13):
 shape=[2,4] if kind=='per-channel' else [1,8]
 if kind=='identity':
  nodes=node('Identity',['input'],['output'],'identity');inits=b'';outs=data(12,value('output',1,shape))
  if tensor_attribute:nodes+=data(5,data(1,'value')+data(5,tensor('attribute',1,[0],[]))+integer(20,4))
 elif kind=='unsupported':
  nodes=node('NotRegisteredDiagnosticOperation',['input'],['output'],'unsupported',domain='org.opencv.csharp.diagnostics')
  inits=b'';outs=data(12,value('output',1,shape))
 else:
  scales=[0.5] if scales is None else scales;zeros=[128] if zeros is None else zeros
  inputs=['input','scale'] if omit_zero else ['input','scale','zero']
  dq_inputs=['quantized','scale'] if omit_zero else ['quantized','scale','zero']
  nodes=b''.join(data(1,n) for n in [node('QuantizeLinear',inputs,['quantized'],'quantize',axis),node('DequantizeLinear',dq_inputs,['output'],'dequantize',axis)])
  scale=tensor('scale',1,scales,scale_shape if scale_shape is not None else ([] if len(scales)==1 else [len(scales)]))
  if external_scale:scale=integer(2,1)+data(8,'scale')+data(13,data(1,'location')+data(2,'must-not-read.bin'))+integer(14,1)
  if ambiguous_scale:scale+=data(4,struct.pack('<f',0.5))
  inits=data(5,scale)
  inits+=data(5,tensor('zero',zero_dtype,zeros,[] if len(zeros)==1 else [len(zeros)]))
  outs=data(12,value('quantized',zero_dtype,shape))+data(12,value('output',1,shape))
 if kind in ['identity','unsupported']:nodes=data(1,nodes)
 graph=nodes+data(2,'diagnostics-'+kind)+inits+data(11,value('input',1,None if unknown_rank else shape))+outs
 if duplicate_input:graph+=data(11,value('input',1,shape))
 b=integer(1,7)+data(2,'OpenCV-CSharp-API synthetic diagnostics')+data(7,graph)+data(8,integer(2,opset))
 if kind=='unsupported':b+=data(8,data(1,'org.opencv.csharp.diagnostics')+integer(2,1))
 return b
def sha(b):return hashlib.sha256(b).hexdigest()
def generate(destination):
 destination.mkdir(parents=True,exist_ok=True);entries=[]
 cases=[('identity',model('identity'),[1,8],[-64,-1.5,-0.5,0,0.5,1.5,10,63.5],None),
 ('qdq',model('qdq'),[1,8],[-100,-1.5,-0.5,0,0.5,1.5,10,100],[0,125,127,128,129,131,148,255]),
 ('per-channel',model('per-channel',[0.5,2.0],[128,10],0),[2,4],[-64,-1,0,63.5,-20,0,2,490],[0,126,128,255,0,10,11,255]),
 ('unsupported',model('unsupported'),[1,8],[0]*8,None),
 ('bad-scale',model('qdq',[-0.5]),[1,8],[0]*8,None),
 ('bad-length',model('per-channel',[0.5,2.0],[128],0),[2,4],[0]*8,None),
 ('absent-zero',model('qdq',omit_zero=True),[1,8],[0]*8,None),
 ('signed-zero',model('qdq',[0.25],[-5],zero_dtype=3),[1,8],[0]*8,None),
 ('implicit-axis',model('per-channel',[0.5]*4,[128]*4),[2,4],[0]*8,None),
 ('negative-axis',model('per-channel',[0.5]*4,[128]*4,-1),[2,4],[0]*8,None),
 ('bad-axis',model('per-channel',[0.5,2.0],[128,10],3),[2,4],[0]*8,None),
 ('bad-axis-length',model('per-channel',[0.5,2.0],[128,10],1),[2,4],[0]*8,None),
 ('bad-scale-nan',model('qdq',[float('nan')]),[1,8],[0]*8,None),
 ('bad-scale-inf',model('qdq',[float('inf')]),[1,8],[0]*8,None),
 ('bad-scale-zero',model('qdq',[0]),[1,8],[0]*8,None),
 ('bad-scale-rank',model('qdq',scale_shape=[1,1]),[1,8],[0]*8,None),
 ('bad-zero-dtype',model('qdq',zeros=[0.0],zero_dtype=1),[1,8],[0]*8,None),
 ('external-scale',model('qdq',external_scale=True),[1,8],[0]*8,None),
 ('tensor-attribute',model('identity',tensor_attribute=True),[1,8],[0]*8,None),
 ('unknown-rank',model('identity',unknown_rank=True),[1,8],[0]*8,None),
 ('bad-duplicate-input',model('identity',duplicate_input=True),[1,8],[0]*8,None),
 ('bad-ambiguous-scale',model('qdq',ambiguous_scale=True),[1,8],[0]*8,None),
 ('future-opset',model('qdq',opset=19),[1,8],[0]*8,None)]
 for name,b,shape,values,quant in cases:
  (destination/(name+'.onnx.base64')).write_text(base64.b64encode(b).decode()+'\n',encoding='ascii')
  outputs=[]
  if name in ['identity','qdq','per-channel']:
   floats=values if name=='identity' else ([ (v-128)*0.5 for v in quant] if name=='qdq' else [(v-(128 if i<4 else 10))*(0.5 if i<4 else 2.0) for i,v in enumerate(quant)])
   if quant is not None:outputs.append(dict(name='quantized',dtype='uint8',shape=shape,sha256=sha(bytes(quant))))
   outputs.append(dict(name='output',dtype='float32',shape=shape,sha256=sha(struct.pack('<'+'f'*len(floats),*floats))))
  spec=dict(schemaVersion=1,modelSha256=sha(b),source='repository synthetic diagnostic fixture '+name,license='Apache-2.0',
   preprocessingRevision='explicit-2d-float32-v1',inputName='input',shape=shape,values=values,expectedOutputs=outputs)
  raw=(json.dumps(spec,indent=2)+'\n').encode();(destination/(name+'.probe.json')).write_bytes(raw)
  entries.append(dict(name=name,modelBytes=len(b),modelSha256=sha(b),specSha256=sha(raw)))
 raw=(json.dumps(dict(schemaVersion=1,license='Apache-2.0',fixtures=entries),indent=2)+'\n').encode()
 (destination/'manifest.json').write_bytes(raw)
 print('DNN_DIAGNOSTICS_FIXTURES_OK count='+str(len(entries)))
if __name__=='__main__':
 p=argparse.ArgumentParser();p.add_argument('--output',type=Path,required=True);generate(p.parse_args().output)
