import csv
from pathlib import Path
import numpy as np
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
root=Path(__file__).resolve().parents[1]
b=root/'build'; results=root/'results'; results.mkdir(exist_ok=True)
def load(name):
    a=np.loadtxt(b/f'{name}.txt'); assert a.shape==(384,2) and np.isfinite(a).all(), name
    return (a[:,0]+1j*a[:,1]).reshape(3,128)
gold=load('gold'); fig,ax=plt.subplots(2,1,figsize=(9,7),layout='constrained');rows=[]
for key,label in [('custom','SSR CORDIC'),('xfft','Xilinx XFFT'),('hdl','HDL Coder')]:
    y=load(key); err=y-gold
    for idx,frame in enumerate(['impulse','tone','noise']):
        mse=np.mean(abs(err[idx])**2); sqnr=10*np.log10(np.mean(abs(gold[idx])**2)/mse) if mse else np.inf
        rows.append((label,frame,sqnr,np.sqrt(mse),abs(err[idx]).max()))
    ax[0].plot(abs(err[2]),label=label,alpha=.8); ax[1].bar(label,rows[-1][2]);ax[1].text(label,rows[-1][2],f'{rows[-1][2]:.2f}',ha='center',va='bottom')
ax[0].set(xlabel='Natural-order FFT bin',ylabel='Absolute complex error (LSB)',title='128-point FFT | identical 14-bit complex noise | seed 2025'); ax[0].legend()
ax[1].set(ylabel='SQNR (dB)',title='Compared with double-precision unscaled FFT');ax[1].margins(y=.15)
fig.savefig(results/'comparison.png',dpi=160)
with (results/'metrics.csv').open('w',newline='') as f:
    w=csv.writer(f);w.writerow(['core','frame','sqnr_dB','complex_rms_LSB','max_complex_error_LSB']);w.writerows(rows)
print(*rows,sep='\n')
