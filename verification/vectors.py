from pathlib import Path
import numpy as np
root = Path(__file__).resolve().parents[1]
b = root / 'build'
b.mkdir(exist_ok=True)
rng = np.random.default_rng(2025)
x = np.zeros((3,128,2), int)
x[0,0] = [8191,-8192]
t = np.arange(128)*2*np.pi*11/128
x[1] = np.rint(6000*np.column_stack((np.cos(t), np.sin(t))))
x[2] = rng.integers(-8192,8192,(128,2))
np.savetxt(b/'input.txt',x.reshape(-1,2),fmt='%d')
y = np.fft.fft(x[:,:,0]+1j*x[:,:,1],axis=1).ravel()
np.savetxt(b/'gold.txt',np.column_stack((y.real,y.imag)),fmt='%.12f')
