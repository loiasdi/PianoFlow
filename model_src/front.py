import torch
from torch import nn
class Spectrogram(nn.Module):
 def __init__(self,n_fft,hop_length,**kw):
  super().__init__();self.stft=nn.Module();self.hop=hop_length
  for name in ['conv_real','conv_imag']:setattr(self.stft,name,nn.Conv1d(1,n_fft//2+1,n_fft,stride=hop_length,bias=False))
 def forward(self,x):
  x=torch.nn.functional.pad(x[:,None,:],(1024,1024),mode='reflect');return (self.stft.conv_real(x).square()+self.stft.conv_imag(x).square()).transpose(1,2)[:,None]
class LogmelFilterBank(nn.Module):
 def __init__(self,n_fft,n_mels,**kw):
  super().__init__();self.melW=nn.Parameter(torch.empty(n_fft//2+1,n_mels))
 def forward(self,x):return 10*torch.log10(torch.clamp(x@self.melW,min=1e-10))
