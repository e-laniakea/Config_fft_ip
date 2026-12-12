"""Audit captured COM8 traces offline. No serial or JTAG APIs are imported."""
import argparse,csv,hashlib,importlib.util,json,math,struct
from pathlib import Path

HERE=Path(__file__).resolve().parent
IP=HERE.parents[1]
EXTRA=json.loads((HERE/'extra/variants.json').read_text())
KEYS=['w14','w24',*EXTRA]

def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def require(test,why):
    if not test:raise ValueError(str(why))

def crc8(data):
    crc=0
    for b in data:
        crc ^= b
        for _ in range(8):
            crc=((crc<<1)^(7 if crc&128 else 0))&255
    return crc

class Replay:
    def __init__(self,trace):
        with trace.open(encoding='utf-8-sig',newline='') as f:self.rows=list(csv.DictReader(f))
        self.num=0
    def trx(self,write,a,v=0,bad=False):
        row=self.rows[self.num]
        self.num+=1
        msg=struct.pack('<BBHI',0xa5,87 if write else 82,a,v)
        request=msg+bytes([crc8(msg)^int(bad)])
        data=bytes.fromhex(row['reply'])
        require(int(row['no'])==self.num and bytes.fromhex(row['request'])==request,('request',self.num))
        require(len(data)==7 and data[0]==90 and data[1]==int(bad) and crc8(data[:-1])==data[-1],
                ('reply',self.num))
        return int.from_bytes(data[2:6],'little')
    def r(self,a):return self.trx(False,a)
    def w(self,a,value):self.trx(True,a,value)
    def check(self,ident):
        require(self.r(0xff00)==ident,'image ID')
        self.w(0xff04,0xa55a0099)
        self.trx(True,0xff04,0x1234,True)
        require(self.r(0xff04)==0xa55a0099,'CRC negative test')

def module(path):
    spec=importlib.util.spec_from_file_location('fft_playback',path)
    mod=importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod

def audit(folder):
    capture=folder/'summary.json'
    rec=json.loads(capture.read_text())
    key=rec['key']
    require(rec['complete'] and key in KEYS,('incomplete',key))
    demo=HERE/'extra' if key in EXTRA else HERE
    build=json.loads((demo/'images'/key/'latest.json').read_text())
    require(build==rec['build'] and min(build['wns'],build['whs'])>=0,('different build',key))
    bit=HERE/build['bit']
    require(sha(bit)==build['bit_sha256'],bit)
    for p,digest in build['sources'].items():require(sha(IP/p)==digest,p)
    jtag=(folder/'jtag.txt').read_text(encoding='utf8',errors='replace').replace('\\','/')
    require(all(s in jtag for s in ('BOARD_PROGRAM_OK ','BOARD_PROBE_OK xc7a35t',
                                    'End of startup status: HIGH',build['bit'])),'JTAG evidence')
    io=Replay(folder/'packets.csv')
    ident=int(build['bridge'],16)
    io.check(ident)
    checker=module(demo/'host.py')
    data=checker.run(io,key) if key in EXTRA else checker.run(io)
    io.check(ident)
    require(io.num==len(io.rows)==rec['packets'],('packet count',key))
    require(data==rec['data'],('replayed data differs',key))
    frames=[]
    for f in data['frames']:
        meets=f['peak_lsb']<=4 and f['sqnr_db']>=95
        frames.append(dict(key=key,frame=f['frame'],tone=f['tone'],direction='IFFT' if f['ifft'] else 'FFT',
              match=f['pass'],strict=meets,latency=f['latency'],cycles=f['cycles'],protocol=f['protocol'],
              matched_bins=128-len(f['mismatch_bins']),peak_lsb=f['peak_lsb'],sqnr_db=f['sqnr_db']))
    require(len(frames)==12 and data['compared_bins']==1536,('frame count',key))
    row=dict(key=key,port=rec['port'],width=data['width'],arch=data['config']['TW_ARCH'],
             frames=len(frames),bins=data['compared_bins'],matched=data['matched_bins'],
             match=data['pass'],strict=all(x['strict'] for x in frames),latency=frames[0]['latency'],
             peak_lsb=max(x['peak_lsb'] for x in frames),min_db=min(x['sqnr_db'] for x in frames),
             wns=build['wns'],whs=build['whs'],packets=io.num,start=rec['start'],finish=rec['finish'],
             run=folder.name,bit_sha256=sha(bit),summary_sha256=sha(capture),
             packets_sha256=sha(folder/'packets.csv'),jtag_sha256=sha(folder/'jtag.txt'))
    return row,frames

def table(name,rows):
    with (HERE/'evidence'/name).open('w',encoding='utf8',newline='') as f:
        w=csv.DictWriter(f,fieldnames=list(rows[0]))
        w.writeheader()
        w.writerows(rows)

def preadder():
    # 128-point radix-2 DIF has six quarter-wave tables at periods 4..128.
    items=[]
    for nb in range(2,8):
        for address in range(1<<(nb-2)):
            angle=2*math.pi*address/(1<<nb)
            c,s=[math.floor(f(angle)*(1<<23)+.5) for f in (math.cos,math.sin)]
            items.append(dict(period=1<<nb,quarter_address=address,cosine=c,sine=s,
                              sum=c+s,difference=c-s,operand_exceeds_s24=max(c,s)>=(1<<23)))
    require(len(items)==63 and max(max(abs(x['sum']),abs(x['difference'])) for x in items)==11863284,
            '14-bit DSP coefficient table')
    require(sum(r['operand_exceeds_s24'] for r in items)==6,'unity entries')
    table('w14_preadder.csv',items)

def chart(rows,cn):
    import matplotlib
    matplotlib.use('Agg')
    import matplotlib.pyplot as plt
    from matplotlib import font_manager
    def t(en,zh):return zh if cn else en
    if cn and not Path('C:/Windows/Fonts/msyh.ttc').exists():return None
    prop=font_manager.FontProperties(fname='C:/Windows/Fonts/msyh.ttc') if cn else None
    ink='#173451'
    muted='#526C85'
    good='#087765'
    missed='#B84C10'
    fig=plt.figure(figsize=(12,3.4+len(rows)*.5))
    def label(x,y,s,size=11,c=ink,bold=False,align='left'):
        fig.text(x,y,s,fontsize=size,fontproperties=prop,fontweight='bold' if bold else 'normal',
                 color=c,ha=align,va='center')
    label(.04,.925,t('XC7A35T output compared with UVM','XC7A35T 实板与 UVM 逐点对照'),21,bold=True)
    summary=(len(rows),sum(r['frames'] for r in rows),sum(r['matched'] for r in rows),sum(r['bins'] for r in rows))
    label(.04,.85,t('%d images   /   %d frames   /   %s of %s complex bins matched',
                    '%d 个镜像   /   %d 帧   /   %s 个频点中 %s 个复数完全一致')%
            (summary if not cn else (summary[0],summary[1],summary[3],summary[2])),13,muted)
    label(.04,.749,t('Configuration','配置'),11,muted)
    label(.202,.749,t('Matched','逐点一致'),11,muted)
    label(.34,.749,t('Peak error (LSB)','峰值误差（LSB）'),11,muted)
    label(.666,.749,t('Minimum SQNR (dB)','最低 SQNR（dB）'),11,muted)
    def axis(x,width,limit,scale,xmin,xmax,ticks):
        ax=fig.add_axes([x,.18,width,.52])
        ax.set_xscale(scale)
        ax.set_xlim(xmin,xmax)
        ax.set_ylim(len(rows)-.5,-.5)
        ax.set_xticks(ticks,list(map(str,ticks)))
        ax.set_yticks([])
        ax.grid(axis='x',color='#E0E9F2')
        ax.tick_params(axis='x',which='both',length=0,colors=muted,pad=6)
        ax.axvline(limit,color=ink,ls='--',lw=1)
        for s in ax.spines.values():s.set_visible(False)
        return ax
    peak=axis(.34,.256,4,'log',.35,400000,[1,4,100,10000])
    sqnr=axis(.666,.268,95,'linear',0,230,[0,50,95,150,200])
    for i,row in enumerate(rows):
        y=.18+.52*(1-(i+.5)/len(rows))
        names={'w14':'14 bit · DSP3','w24':'24 bit · DSP3','n128_w24_a1':'24 bit · DSP4',
               'n128_w15_a1':'15 bit · DSP4','edge_iter8':'ITER = 8','edge_tw8':'TW_W = 8',
               'edge_w8':'W_IN = 8','edge_f0':'W_FRAC = 0'}
        label(.04,y,names.get(row['key'],row['key']))
        label(.202,y,f"{row['matched']}/{row['bins']}",11,good if row['match'] else missed)
        for ax,value,meets in ((peak,row['peak_lsb'],row['peak_lsb']<=4),(sqnr,row['min_db'],row['min_db']>=95)):
            c=good if meets else missed
            ax.scatter(value,i,s=58,color=c,zorder=3,edgecolor='white')
            left=(ax is peak and value<4) or (ax is sqnr and 62<value<95)
            ax.annotate(f'{value:.2f}',(value,i),xytext=(-7 if left else 7,0),textcoords='offset points',
                        fontsize=10.5,color=c,va='center',ha='right' if left else 'left',fontweight='bold')
    label(.04,.06,t('128 points, 1 lane. Dashed lines mark 4 LSB and 95 dB. Orange indicates a missed criterion.',
                    '128 点单路。虚线为 4 LSB 和 95 dB 门限，橙色表示该项未达标。'),11,muted)
    name='board_cn.png' if cn else 'board.png'
    fig.savefig(HERE/'evidence'/name,dpi=120)
    plt.close(fig)
    return name

def document(rows,cn):
    def t(en,zh):return zh if cn else en
    lines=['# '+t('XC7A35T hardware readback','XC7A35T 实板逐点回读'),'',
        '[CSV](evidence/board_measurements.csv) · [Frames / 逐帧](evidence/board_frames.csv)','']
    try: picture=chart(rows,cn)
    except ImportError: picture=None
    if picture:lines += ['![XC7A35T](evidence/'+picture+')','']
    counts=(len(rows),sum(r['frames'] for r in rows),sum(r['matched'] for r in rows),
            sum(r['bins'] for r in rows),sum(r['packets'] for r in rows),sum(r['strict'] for r in rows))
    lines += [t('Vivado 2022.2, 50 MHz, CH340 on COM8. %d images, %d frames, %d/%d complex bins matched UVM. '
                'Offline replay verified %d transactions and reproduced the saved results. %d images met both 4 LSB and 95 dB.',
                'Vivado 2022.2，50 MHz，CH340 接 COM8。%d 个镜像、%d 帧，%d/%d 个复数频点与 UVM 完全一致。'
                '离线核对了 %d 个收发事务，重放所得结果与保存的实测记录一致。%d 个镜像同时达到 4 LSB 和 95 dB。')%counts,'',
        t('| Image | Bits | Matched bins | Peak LSB | Min dB | Both limits | Latency | WNS / WHS ns |',
          '| 镜像 | 位宽 | 一致频点 | 峰值 LSB | 最低 dB | 两项均达标 | 延迟（拍） | WNS / WHS ns |'),
        '|---|---:|---:|---:|---:|---|---:|---:|']
    for r in rows:
        strict=t('Yes','是') if r['strict'] else t('No','否')
        lines.append(f"| [{r['key']}](runs/{r['run']}/summary.json) | {r['width']} | {r['matched']}/{r['bins']} | "
                     f"{r['peak_lsb']:.3f} | {r['min_db']:.2f} | {strict} | {r['latency']} | +{r['wns']:.3f} / +{r['whs']:.3f} |")
    lines += ['',t('Each image runs 128 points on one lane. Six FFT and six unscaled IFFT frames use bins 7, 13, 127, 85, 1 and 39. '
        'The FPGA streams each frame from a ROM at 50 MHz after a fresh reset. The PC reads every signed output over UART. '
        'UVM sent consecutive frames. This comparison checks the same samples and directions, with independent reset and idle timing. '
        'It does not cover continuous multi-frame operation, 2048 points, eight lanes or other clock rates.',
        '每个镜像均为 128 点单路，频点 7、13、127、85、1、39 各做 FFT 和无缩放 IFFT。FPGA 每帧复位后以 50 MHz 从 ROM 连续送样，'
        '上位机用串口读回所有有符号实部和虚部。UVM 连续发帧，板上逐帧重启，比较相同输入和方向。'
        '本项未覆盖板上多帧连续吞吐、2048 点、8 路或其他时钟。'),'',
        t('Every row links to its board run. The CSV retains file hashes. Replay checks the bitstream and source hashes, '
          'JTAG startup, image ID, rejected CRC writes, response CRCs, request order, all bins, direction, timing and protocol status. '
          'A reduced-resolution setting can match UVM exactly and still miss the accuracy limits.',
          '镜像链接指向实测记录，CSV 保留文件哈希。离线重放核对 bit 与源码哈希、JTAG 启动、镜像 ID、错误 CRC 写入被拒、'
          '回包 CRC、请求顺序、全部频点、方向、延迟与协议状态。低精度设置即使与 UVM 逐点相同，也可能达不到原精度门限。'),'',
        t('The 14-bit three-product build carries 12 REQP-1724 pre-adder warnings. The generic D-port recommendation is signed 24-bit data. '
          'At unity a coefficient can reach 2^23. The actual operation uses a signed 25-bit sum or difference. '
          'Both operands are quarter-wave cosine and sine at the same angle, so the absolute result is bounded by sqrt(2) × 2^23 + 1, '
          'within the 25-bit range. This bound applies to the generated coefficient table only. '
          'The board results cover the listed inputs and do not establish safety for arbitrary operands.',
          '14 位三乘镜像保留 12 个 REQP-1724 预加器提示。通用建议限制 D 口为有符号 24 位，单位系数可能达到 2^23。'
          '实际预加结果为有符号 25 位。两个操作数是同角度的四分之一波余弦和正弦，和或差的绝对值最多为 sqrt(2) × 2^23 + 1，'
          '在 25 位范围内。这个界限只适用于生成的系数表，实测也只覆盖列出的输入，不能外推到任意预加器操作数。')]
    lines+=['',t('The [independent table check](evidence/w14_preadder.csv) covered all 63 quarter-wave entries for periods 4 to 128. '
                 'The six unity entries exceed signed 24-bit range by one. The largest absolute pre-adder output was 11,863,284 against a limit of 16,777,215.',
                 '[独立枚举](evidence/w14_preadder.csv)覆盖周期 4 至 128 的全部 63 个四分之一波表项，六个单位系数比 24 位有符号上限大 1。'
                 '预加输出的最大绝对值为 11,863,284，低于 25 位有符号正上限 16,777,215。')]
    if any(r['key']=='edge_f0' for r in rows):
        lines+=['',t('The zero-guard-bit image meets hold timing by only 0.007 ns. Recheck timing after any change.',
                     '零小数保护位镜像的保持时间裕量仅 0.007 ns，任何修改均需重新核查时序。')]
    lines+=['',t('Replay from the IP root using','从 IP 根目录离线重放'),'',
            '`python -B demo/rev4/board_results.py`','']
    (HERE/('BOARD_CN.md' if cn else 'BOARD.md')).write_text('\n'.join(lines),encoding='utf8')

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--runs',type=Path,default=HERE/'runs')
    p.add_argument('--partial',action='store_true')
    args=p.parse_args()
    rows=[]
    frames=[]
    for key in KEYS:
        captures=sorted(args.runs.glob('*_'+key+'/summary.json'))
        if not captures:
            if args.partial or not ((HERE/'extra' if key in EXTRA else HERE)/'images'/key/'latest.json').is_file():continue
            raise ValueError('Missing capture '+key)
        row,results=audit(captures[-1].parent)
        require(row['key']==key,key)
        rows.append(row)
        frames.extend(results)
        print(key,row['matched'],row['packets'],'strict',row['strict'])
    require(len(rows)>0,'no board runs')
    table('board_measurements.csv',rows)
    table('board_frames.csv',frames)
    preadder()
    for cn in False,True:document(rows,cn)
    if not all(row['match'] for row in rows):raise SystemExit(2)

if __name__=='__main__':main()
