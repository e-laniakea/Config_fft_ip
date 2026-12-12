"""Independent iterative, radix-2 DIF model for the 128x1 resolution cases.

No RTL tables, intermediate signals or simulation outputs are used to predict
the results. Coordinate and coefficient computations use Python integers.
"""
import math

def round_even(x, bits):
    if bits == 0: return x
    base, tail = divmod(x, 1<<bits)
    half = 1<<(bits-1)
    return base + int(tail>half or (tail==half and base%2))

def rotate(x, y, k, m, width, arch, iterations, tw, full_precision):
    # (k,m) represents a rotation of -k/m turns.
    quadrant, residual = divmod((-4*k)% (4*m),m)
    for _ in range(quadrant): x,y = -y,x
    if not residual: return x,y
    if arch:
        bits = 38 if full_precision and width>14 and tw==25 else tw-2
        angle = math.pi*residual/(2*m)
        c,s = (round(f(angle)*(1<<bits)) for f in (math.cos,math.sin))
        return round_even(x*c-y*s,bits),round_even(x*s+y*c,bits)
    wide = full_precision and width>14 and iterations>=22
    phase_bits = 44 if wide else 28
    gain_bits = 40 if wide else 24
    gain = math.prod(1/math.hypot(1,2**-i) for i in range(48))
    coeff = round((1<<gain_bits)*gain)
    z = (residual << (phase_bits-2))//m
    x,y = x<<4,y<<4
    steps = iterations+14 if wide else iterations
    for i in range(steps):
        alpha = round(math.atan(2**-i)*(1<<phase_bits)/(2*math.pi))
        shift=i
        if not wide and i==iterations-1 and i>=15:
            if abs(z)<(alpha+1)//2: break
            if abs(z)>3*alpha//2: shift-=1
        sign = 1 if z>=0 else -1
        x,y,z = x-sign*(y>>shift),y+sign*(x>>shift),z-sign*alpha
    offset = 1<<(gain_bits+3)
    return (x*coeff+offset)>>(gain_bits+4), (y*coeff+offset)>>(gain_bits+4)

def compute(samples, inverse, config, full_precision=True):
    nl, pl, width, arch, iterations, tw, frac = config
    if (nl,pl)!=(7,0): raise ValueError('reference is radix-2 N128 P1 only')
    sign = -1 if inverse else 1
    buf = [(int(x.real)<<frac,(sign*int(x.imag))<<frac) for x in samples]
    for depth in range(nl,0,-1):
        m=1<<depth
        for start in range(0,len(buf),m):
            for k in range(m//2):
                i=start+k
                j=i+m//2
                a,b=buf[i]
                c,d=buf[j]
                buf[i]=(a+c,b+d)
                buf[j]=rotate(a-c,b-d,k,m,width,arch,iterations,tw,full_precision)
    result=[]
    for k in range(128):
        x,y=buf[int(f'{k:07b}'[::-1],2)]
        result.append((round_even(x,frac),sign*round_even(y,frac)))
    return result
