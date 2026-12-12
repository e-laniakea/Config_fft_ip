"""Render the seven 24-bit comparisons from the archived UVM output table."""
from pathlib import Path
import csv
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
from matplotlib import font_manager

ROOT=Path(__file__).resolve().parent/'evidence'
INK='#172F48'
BLUE='#087765'
ORANGE='#B84C10'
GRAY='#54687A'

def draw(cn):
    with (ROOT/'comparison.csv').open() as f:
        rows={r['case']:r for r in csv.DictReader(f)}
    keys=[f'n{n}_w24_a{a}' for n in (2048,128) for a in range(3)]+['n128_w24_max']
    def t(en,zh):return zh if cn else en
    labels=['CORDIC',t('4 products','四乘 DSP'),t('3 products','三乘 DSP')]*2+[t('CORDIC, 24 stages','CORDIC，24 级')]
    prop=font_manager.FontProperties(fname='C:/Windows/Fonts/msyh.ttc') if cn else None
    def label(fig,x,y,string,fs=13,color=INK,align='left',bold=False):
        fig.text(x,y,string,ha=align,va='center',fontsize=fs,color=color,
                 fontproperties=prop,fontweight='bold' if bold else 'normal')
    fig=plt.figure(figsize=(12.4,6.7),facecolor='white')
    label(fig,.045,.925,t('24-bit FFT and IFFT accuracy','24 位 FFT 和 IFFT 精度对照'),23,bold=True)
    label(fig,.045,.859,t('12 full-scale tone frames per row. Simulation measurements from the UVM output files.',
                          '每组 12 帧满幅单音。数据来自 UVM 输出文件，均为仿真测量。'),12,GRAY)
    label(fig,.045,.754,t('N × lanes','点数 × 路数'),11,GRAY)
    label(fig,.161,.754,t('Rotator','旋转架构'),11,GRAY)
    label(fig,.35,.802,t('Peak error (LSB, log scale)','峰值误差（LSB，对数坐标）'),12,bold=True)
    label(fig,.35,.754,t('Previous','修改前'),11,ORANGE)
    label(fig,.452,.754,t('Revised','修改后'),11,BLUE)
    label(fig,.574,.754,t('Limit 4 LSB','门限 4 LSB'),11,GRAY)
    label(fig,.94,.802,t('Minimum SQNR','最低 SQNR'),12,align='right',bold=True)
    label(fig,.94,.754,t('Revised, dB','修改后，dB'),11,GRAY,'right')
    ax=fig.add_axes([.35,.16,.43,.554])
    ax.set_xscale('log')
    ax.set_xlim(.2,9500)
    ax.set_ylim(6.5,-.5)
    ax.set_xticks([1,10,100,1000],['1','10','100','1000'])
    ax.tick_params(axis='x',which='both',length=0,colors=GRAY,pad=5)
    ax.set_yticks([])
    ax.grid(axis='x',color='#E1EAF0')
    for spine in ax.spines.values():spine.set_visible(False)
    ax.axvline(4,color=GRAY,ls='--',lw=1)
    for i,key in enumerate(keys):
        row=rows[key]
        old,new=map(float,(row['old_peak'],row['new_peak']))
        y=.16+.554*(1-(i+.5)/7)
        label(fig,.045,y,'2048 × 8' if i<3 else '128 × 1',12)
        label(fig,.161,y,labels[i],12)
        label(fig,.94,y,f"{float(row['new_min_db']):.2f}",13,INK,'right')
        ax.plot([new,old],[i,i],color='#9BB1BF',lw=2,zorder=1)
        for v,c,offset,align in ((new,BLUE,-7,'right'),(old,ORANGE,7,'left')):
            ax.scatter(v,i,s=48,color=c,edgecolor='white',zorder=3)
            ax.annotate(f'{v:.2f}',(v,i),xytext=(offset,0),textcoords='offset points',
                        ha=align,va='center',fontsize=10.5,color=c,fontweight='bold')
    label(fig,.045,.048,t('Last row uses 8 fractional guard bits. The four reduced-resolution cases are reported separately.',
                         '末行为 8 位小数保护位配置。另 4 组低精度边界未达到原门限，详见表格。'),11,GRAY)
    fig.savefig(ROOT/('precision_cn.png' if cn else 'precision.png'),dpi=125)
    plt.close(fig)

if __name__=='__main__':
    draw(False)
    if Path('C:/Windows/Fonts/msyh.ttc').is_file():draw(True)
