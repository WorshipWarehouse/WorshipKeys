#include "Synth.h"
#include "CreamCoat.h"
#include "ShimmerPitch.h"
#include <math.h>
#include <stdlib.h>
#include <stdatomic.h>
#include <string.h>
_Static_assert(ATOMIC_INT_LOCK_FREE == 2 && ATOMIC_LLONG_LOCK_FREE == 2,"Output metering requires lock-free atomics");
struct SKOutputMeter {
 atomic_uint peak,rms;
 atomic_ullong frames,invalid,overload;
};
static unsigned meter_bits(float x){unsigned value;memcpy(&value,&x,sizeof(value));return value;}
static float meter_float(unsigned x){float value;memcpy(&value,&x,sizeof(value));return value;}
SKOutputMeter *sk_output_meter_create(void){
 SKOutputMeter*m=calloc(1,sizeof(*m));if(!m)return NULL;
 atomic_init(&m->peak,0);atomic_init(&m->rms,0);atomic_init(&m->frames,0);atomic_init(&m->invalid,0);atomic_init(&m->overload,0);return m;
}
void sk_output_meter_destroy(SKOutputMeter*m){free(m);}
void sk_output_meter_process(SKOutputMeter*m,const float*l,const float*r,uint32_t n){
 if(!m||!l||!r||!n)return;
 float peak=0;double sum=0;uint64_t invalid=0,overload=0;
 for(uint32_t i=0;i<n;i++){
  float v[2]={l[i],r[i]};for(int c=0;c<2;c++){
   if(!isfinite(v[c])){invalid++;continue;}
   float a=fabsf(v[c]);peak=fmaxf(peak,a);sum+=(double)v[c]*v[c];if(a>=1)overload++;
  }
 }
 atomic_store_explicit(&m->peak,meter_bits(peak),memory_order_relaxed);
 atomic_store_explicit(&m->rms,meter_bits((float)sqrt(sum/((double)n*2))),memory_order_relaxed);
 atomic_fetch_add_explicit(&m->frames,n,memory_order_relaxed);
 atomic_fetch_add_explicit(&m->invalid,invalid,memory_order_relaxed);
 atomic_fetch_add_explicit(&m->overload,overload,memory_order_relaxed);
}
void sk_output_meter_read(SKOutputMeter*m,float*p,float*r,uint64_t*f,uint64_t*i,uint64_t*o){
 if(!m)return;
 if(p)*p=meter_float(atomic_load_explicit(&m->peak,memory_order_relaxed));
 if(r)*r=meter_float(atomic_load_explicit(&m->rms,memory_order_relaxed));
 if(f)*f=atomic_load_explicit(&m->frames,memory_order_relaxed);
 if(i)*i=atomic_load_explicit(&m->invalid,memory_order_relaxed);
 if(o)*o=atomic_load_explicit(&m->overload,memory_order_relaxed);
}
#define VOICES 192
#define BUSES 16
#define DELAY 96000
#define QUEUE 2048
#define TAU 6.283185307179586
// All state below, except the command queue and emergency flag, belongs to the audio thread.
typedef struct { int kind,key,pitch,instrument,layer; float value,seconds,a,b,d; } Command;
typedef struct { int active,key,instrument,layer,releasing,held; double phase,phase2,step,age; float env,velocity; } Voice;
typedef struct { float b0,b1,b2,a1,a2,z1,z2; } Biquad;
// Independent StageKeys dense reverb network; no third-party DSP in this state.
// DenseReverb/dense_prepare/dense_process: MIT, see Licenses/StageKeys-Dense-Reverb-MIT.txt.
typedef struct {
 float low[8],dc[8],offset[8],feedback[8],cache[12],mix[2],damping[2],crossInput;
 double oscSin[8],oscCos[8],stepSin[8],stepCos[8];
 int ready;
} DenseReverb;
typedef struct { DenseReverb reverb; float p[32],z[12],coef[8],shiftPhase,stereo; int custom; Biquad eq[8],clipShelfTarget;float clipStageControl[8];float shimmerControl[4],shimmerStageControl[5],delayLevels[2];double clipControl[3];int shimmerReady,shimmerStageReady,clipReady,flangerReady;float delayPrevious,delayTarget,delayMix;int delayReady; } EffectState;
struct SKSynth {
 double rate;
 int delayLength,predelayLength;
 Voice voices[VOICES];
 Command queue[QUEUE];
 _Atomic unsigned read,write;
 _Atomic int emergency;
 int sustain;
 float adsr[BUSES][4],preGain[BUSES],cutoff[BUSES];
 int customEnvelope[BUSES],voiceLimit[BUSES],compressEnabled[BUSES];
 Biquad filter[BUSES],eq[BUSES][8];
 float compressorInput[BUSES],compressorWet[BUSES];
 float threshold[BUSES],ratio[BUSES],compAttack[BUSES],compRelease[BUSES],makeup[BUSES],detector[BUSES];
 float gain[BUSES],target[BUSES],delta[BUSES],pan[BUSES];
 unsigned remaining[BUSES];
 int blockSustain[BUSES],fxKind[BUSES][3],delayPosition[BUSES][3];
 float fxAmount[BUSES][3],fxCurrent[BUSES][3],tone[BUSES][3];
 float *delay[BUSES][3],*predelay[BUSES][3];
 int predelayPosition[BUSES][3];
 int sharedDelayHistory[3]; // Imported stereo delay can write to an inactive right slot.
 _Atomic(SKCreamCoat*) cream[BUSES][3];
 _Atomic(SKShimmerPitch*) shimmer[BUSES][3];
 double fxPhase[BUSES][3];
 float clockTempo;
 int stereoSide;
 EffectState effect[BUSES][3];
};
static SKSynth *create_engine(double rate,int buses,double seconds) {
 SKSynth *s=calloc(1,sizeof(*s)); if(!s) return NULL;
 for(int l=0;l<BUSES;l++)for(int k=0;k<3;k++){atomic_init(&s->cream[l][k],NULL);atomic_init(&s->shimmer[l][k],NULL);}
 s->delayLength=(int)fmax(DELAY,fmin(16,seconds)*rate);
 s->predelayLength=(int)ceil(rate*.2)+2;
 atomic_init(&s->read,0);atomic_init(&s->write,0);atomic_init(&s->emergency,0);
 for(int l=0;l<buses;l++)for(int k=0;k<3;k++){s->delay[l][k]=calloc(s->delayLength,sizeof(float));s->predelay[l][k]=calloc(s->predelayLength,sizeof(float));if(!s->delay[l][k]||!s->predelay[l][k]){sk_destroy(s);return NULL;}}
 s->rate=rate;s->clockTempo=72; for(int i=0;i<BUSES;i++){s->gain[i]=s->target[i]=0.5f;s->preGain[i]=1;s->compressorInput[i]=1;s->compressorWet[i]=1;s->voiceLimit[i]=64;s->cutoff[i]=20000;s->filter[i].b0=1;for(int k=0;k<8;k++)s->eq[i][k].b0=1;} return s;
}
SKSynth *sk_create(double rate){return create_engine(rate,BUSES,2);}
SKSynth *sk_create_effects(double rate){return create_engine(rate,1,2);}
SKSynth *sk_create_effects_with_capacity(double rate,double seconds){return create_engine(rate,1,seconds);}
void sk_destroy(SKSynth *s){if(!s)return;for(int l=0;l<BUSES;l++)for(int k=0;k<3;k++){sk_cream_destroy(atomic_load(&s->cream[l][k]));free(atomic_load(&s->shimmer[l][k]));free(s->delay[l][k]);free(s->predelay[l][k]);}free(s);}
static void clear_delay(SKSynth *s,int layer,int slot){
 SKCreamCoat *cream=atomic_load_explicit(&s->cream[layer][slot],memory_order_acquire);
 if(cream)sk_cream_reset(cream);
 sk_pitch_reset(atomic_load_explicit(&s->shimmer[layer][slot],memory_order_acquire));
 if(s->predelay[layer][slot])memset(s->predelay[layer][slot],0,s->predelayLength*sizeof(float));
 if(s->delay[layer][slot])memset(s->delay[layer][slot],0,s->delayLength*sizeof(float));
 s->predelayPosition[layer][slot]=0;
 if(layer==0)s->sharedDelayHistory[slot]=0;
 EffectState *effect=&s->effect[layer][slot];
 effect->delayReady=0;
 effect->delayMix=effect->delayPrevious=effect->delayTarget=0;
 effect->flangerReady=0;
}
static void clear_active_delay(SKSynth *s,int layer,int slot){
 // Allocation and kind changes leave inactive histories empty. An imported
 // stereo delay is the only path that can write to an inactive slot.
 if(s->fxKind[layer][slot]||(layer==0&&s->sharedDelayHistory[slot]))clear_delay(s,layer,slot);
}
static void enqueue(SKSynth *s,Command c) {
 unsigned w=atomic_load_explicit(&s->write,memory_order_relaxed);
 unsigned next=(w+1)%QUEUE;
 if(next==atomic_load_explicit(&s->read,memory_order_acquire)) { atomic_store(&s->emergency,1); return; }
 s->queue[w]=c; atomic_store_explicit(&s->write,next,memory_order_release);
}
void sk_note_on(SKSynth *s,int key,int pitch,int instrument,int layer,float velocity){
 if(pitch<0||pitch>127||layer<0||layer>=BUSES||instrument<0||instrument>2)return;
 enqueue(s,(Command){.kind=1,.key=key,.pitch=pitch,.instrument=instrument,.layer=layer,.value=fminf(1,fmaxf(0,velocity))});
}
void sk_note_off_channel(SKSynth *s,int key,int layer,int forceRelease){if(layer>=0&&layer<BUSES)enqueue(s,(Command){.kind=16,.key=key,.layer=layer,.instrument=forceRelease});}
void sk_note_off(SKSynth *s,int key){enqueue(s,(Command){.kind=2,.key=key});}
void sk_gain(SKSynth *s,int layer,float gain,float seconds){if(layer>=0&&layer<BUSES)enqueue(s,(Command){.kind=3,.layer=layer,.value=fminf(4,fmaxf(0,gain)),.seconds=fminf(30,fmaxf(0,seconds))});}
void sk_effect(SKSynth *s,int layer,int slot,int kind,float amount){
 if(layer<0||layer>=BUSES||slot<0||slot>=3||kind<0||kind>17)return;
 // Allocate on the control thread, publish once, and retain through bypass/panic.
 if(kind==13&&!atomic_load_explicit(&s->cream[layer][slot],memory_order_acquire)){
  SKCreamCoat*c=sk_cream_create(s->rate),*expected=NULL;
  if(c&&!atomic_compare_exchange_strong(&s->cream[layer][slot],&expected,c))sk_cream_destroy(c);
 }
 if(kind==10&&!atomic_load_explicit(&s->shimmer[layer][slot],memory_order_acquire)){
  SKShimmerPitch*p=sk_pitch_create(),*expected=NULL;
  if(p&&!atomic_compare_exchange_strong(&s->shimmer[layer][slot],&expected,p))free(p);
 }
 enqueue(s,(Command){.kind=5,.layer=layer,.key=slot,.instrument=kind,.value=fminf(1,fmaxf(0,amount))});
}
void sk_pan(SKSynth *s,int layer,float pan){if(layer>=0&&layer<BUSES)enqueue(s,(Command){.kind=6,.layer=layer,.value=fminf(1,fmaxf(-1,pan))});}
void sk_block_sustain(SKSynth *s,int layer,int enabled){if(layer>=0&&layer<BUSES)enqueue(s,(Command){.kind=7,.layer=layer,.value=enabled?1:0});}
void sk_clock(SKSynth *s,float tempo){enqueue(s,(Command){.kind=8,.value=fminf(300,fmaxf(20,tempo))});}
void sk_sustain(SKSynth *s,int on){enqueue(s,(Command){.kind=4,.value=on?1:0});}
void sk_panic(SKSynth *s){enqueue(s,(Command){.kind=9});}
void sk_panic_channel(SKSynth *s,int layer){if(layer>=0&&layer<BUSES)enqueue(s,(Command){.kind=18,.layer=layer});}
void sk_release_voices(SKSynth*s,int layer){if(layer>=0&&layer<BUSES)enqueue(s,(Command){.kind=22,.layer=layer});}
static float bounded(float x,float lo,float hi){return isfinite(x)?fminf(hi,fmaxf(lo,x)):lo;}
void sk_envelope(SKSynth*s,int l,float a,float d,float u,float r){if(l>=0&&l<BUSES)enqueue(s,(Command){.kind=10,.layer=l,.value=bounded(a,.001,30),.seconds=bounded(d,.001,30),.a=bounded(u,0,1),.b=bounded(r,.001,30)});}
void sk_voice_limit(SKSynth*s,int l,int n){if(l>=0&&l<BUSES)enqueue(s,(Command){.kind=11,.layer=l,.key=n<1?1:n>64?64:n});}
void sk_sampler_gain(SKSynth*s,int l,float g){if(l>=0&&l<BUSES)enqueue(s,(Command){.kind=12,.layer=l,.value=bounded(g,0,4)});}
void sk_filter(SKSynth*s,int l,float f,float q){if(l>=0&&l<BUSES)enqueue(s,(Command){.kind=13,.layer=l,.value=bounded(f,20,20000),.a=bounded(q,.1,10)});}
void sk_eq(SKSynth*s,int l,int band,float f,float db,float q){if(l>=0&&l<BUSES&&band>=0&&band<8)enqueue(s,(Command){.kind=14,.layer=l,.key=band,.value=bounded(f,20,20000),.a=bounded(db,-24,24),.b=bounded(q,.1,10)});}
void sk_compressor(SKSynth*s,int l,int on,float db,float ratio,float a,float r,float makeup){if(l>=0&&l<BUSES)enqueue(s,(Command){.kind=15,.layer=l,.key=on!=0,.value=bounded(db,-60,0),.seconds=bounded(ratio,1,20),.a=bounded(a,.0001,1),.b=bounded(r,.001,5),.d=bounded(makeup,-24,24)});}
void sk_compressor_blend(SKSynth*s,int l,float input,float wet){if(l>=0&&l<BUSES)enqueue(s,(Command){.kind=20,.layer=l,.value=bounded(input,-24,24),.a=bounded(wet,0,1)});}

static void coefficients(Biquad*b,double rate,float f,float q,float db,int peak){
 double w=TAU*fmin(f,rate*.45)/rate,cs=cos(w),sn=sin(w),alpha=sn/(2*q),A=pow(10,db/40),a0;
 if(peak){a0=1+alpha/A;b->b0=(1+alpha*A)/a0;b->b1=-2*cs/a0;b->b2=(1-alpha*A)/a0;b->a1=-2*cs/a0;b->a2=(1-alpha/A)/a0;}
 else{a0=1+alpha;b->b0=(1-cs)/2/a0;b->b1=(1-cs)/a0;b->b2=b->b0;b->a1=-2*cs/a0;b->a2=(1-alpha)/a0;}
}
static void equalizer(Biquad*b,double rate,int band,float f,float db,float q){
 if((band==0&&f<=20)||(band==7&&f>=20000)){b->b0=1;b->b1=b->b2=b->a1=b->a2=0;return;}
 if(band>=2&&band<=5){coefficients(b,rate,f,q,db,1);return;}
 if(band==7){coefficients(b,rate,f,q,0,0);return;}
 double w=TAU*fmin(f,rate*.45)/rate,c=cos(w),a=sin(w)/(2*q),A=pow(10,db/40),t=2*sqrt(A)*a,a0;
 if(band==0){a0=1+a;b->b0=(1+c)/2/a0;b->b1=-(1+c)/a0;b->b2=b->b0;b->a1=-2*c/a0;b->a2=(1-a)/a0;}
 else if(band==1){a0=(A+1)+(A-1)*c+t;b->b0=A*((A+1)-(A-1)*c+t)/a0;b->b1=2*A*((A-1)-(A+1)*c)/a0;b->b2=A*((A+1)-(A-1)*c-t)/a0;b->a1=-2*((A-1)+(A+1)*c)/a0;b->a2=((A+1)+(A-1)*c-t)/a0;}
 else{a0=(A+1)-(A-1)*c+t;b->b0=A*((A+1)+(A-1)*c+t)/a0;b->b1=-2*A*((A-1)+(A+1)*c)/a0;b->b2=A*((A+1)+(A-1)*c-t)/a0;b->a1=2*((A-1)-(A+1)*c)/a0;b->a2=((A+1)-(A-1)*c-t)/a0;}
}
static float process(Biquad*b,float x){float y=b->b0*x+b->z1;b->z1=b->b1*x-b->a1*y+b->z2;b->z2=b->b2*x-b->a2*y;return y;}
static const float effectDefault[18][32]={
{},
{20000,0.707,1},
{0.8,3,1,0},
{0.3,1,1000,0.5,0},
{10,5000,1},
{0.68,0.4,0.2,1,1,0},
{0,20,60,2,-40,0,0},
{20,0,0.707,70,0,0.707,100,0,0.707,250,0,0.707,1000,0,0.707,2500,0,0.707,7500,0,0.707,20000,0,0.707},
{0.2,0.5,0.8,0.5},
{0},
{0.75,0.66,0.9,0.75,0.5,100,10000,1,0.2,1,0},
{0.96,402,4877,0.4,2,0},
{12,0.2,0},
{0.5,0,0.3,100,20000,0,1,0.8,0.4,1},
{1,44,402,2.5,0,0,0.5,18,130,0.9,0.82,0.35},
{20,0.5,0.5,100,14000,0.33,0.2,1,0.8,0.4,1},
{20,.2,70,1,410,6000,.65,.51,60,.7,.3},
{15,170,-16,.45,4400,5300,0,980,0,5,0},
};
static const float effectMin[18][32]={
{},
{20,0.1,0},
{0,0.01,0,0},
{0,0.0625,20,0,0},
{2,100,0},
{0,0,0,-24,0,0},
{-24,0.1,1,1,-60,0,-24},
{20,-24,0.1,20,-24,0.1,20,-24,0.1,20,-24,0.1,20,-24,0.1,20,-24,0.1,20,-24,0.1,20,-24,0.1},
{0.1,0,-0.95,0,0},
{-96},
{0,0,0,0,0,20,200,0,0,0},
{0,20,600,0,-24,0},
{-24,0,0},
{0,0,0,20,200,0,0,0,0,0},
{0,1,120,0.1,0,-24,0,1,0,0,0,0},
{0,0,0,20,200,0,0,0.01,0,0},
{0,0,1,0,20,20,0,0,0,0,0},
{0,20,-100,0,20,20,-30,20,-60,-60,0},
};
static const float effectMax[18][32]={
{},
{20000,10,1},
{1,20,1,1},
{0.95,2,20000,1,1},
{24,48000,1},
{20,1,0.95,12,1,1},
{24,1000,3000,20,0,1,24},
{20000,24,10,20000,24,10,20000,24,10,20000,24,10,20000,24,10,20000,24,10,20000,24,10,20000,24,10},
{10,1,0.95,1,1},
{6},
{1,0.95,1,1,1,2000,20000,1,1,1,1},
{1,800,20000,1,12,1},
{24,1,1},
{1,200,0.95,2000,20000,1,10,1,1,1,5},
{2,120,600,10,1,12,1,100,200,1,1,1},
{200,1,0.95,2000,20000,1,1,10,1,1,1,1},
{200,1,1000,1,20000,20000,20,1,360,1,1},
{100,20000,100,1,20000,20000,30,20000,60,60,1},
};
static const int effectCount[18]={0,3,4,5,3,6,7,24,5,1,11,6,3,11,12,12,11,11};

// Delay taps interpolate bounded preallocated memory. All state is render-owned.
static inline int next_delay_position(int position,int capacity){
 return position+1==capacity?0:position+1;
}
static float tap_capacity(const float *buffer,int pos,float offset,int capacity){
 offset=fminf(capacity-2,fmaxf(1,offset));
 double at=(double)pos-(double)offset;
 if(at<0)at+=capacity; // Both the write position and clamped offset are within one ring.
 int whole=(int)at;
 float f=(float)(at-whole);
 int i=whole==capacity?0:whole;
 return buffer[i]*(1-f)+buffer[next_delay_position(i,capacity)]*f;
}
// MIT Signalsmith DSP's cubic interpolator uses four adjacent samples and a
// spline polynomial. This C adaptation keeps StageKeys' existing circular,
// preallocated storage and adds no render-time allocation or framework code.
static float tap_cubic_capacity(const float *buffer,int pos,float offset,int capacity){
 offset=fminf(capacity-3,fmaxf(2,offset));
 double at=(double)pos-(double)offset;
 if(at<0)at+=capacity;
 int whole=(int)at;
 float f=(float)(at-whole);
 int i=whole==capacity?0:whole;
 int next=next_delay_position(i,capacity);
 float a=buffer[i==0?capacity-1:i-1],b=buffer[i],c=buffer[next],d=buffer[next_delay_position(next,capacity)];
 float cb=c-b,k1=(c-a)*.5f,k3=k1+(d-b)*.5f-cb*2;
 return b+f*(k1+f*(cb-k1-k3+f*k3));
}
#define tap(buffer,pos,offset) tap_capacity(buffer,pos,offset,s->delayLength)
#define tap_cubic(buffer,pos,offset) tap_cubic_capacity(buffer,pos,offset,s->delayLength)
// Antiderivative-antialiased tanh for the Stage Overdrive core. The divided
// difference integrates the transfer curve between adjacent samples; it is
// independent DSP and adds no resampling buffer or render allocation.
static double tanh_integral(double x){double ax=fabs(x);return ax+log1p(exp(-2*ax));}
static float tanh_adaa(float current,float previous){
 float difference=current-previous;
 if(fabsf(difference)<1e-5f)return tanhf(.5f*(current+previous));
 return (float)((tanh_integral(current)-tanh_integral(previous))/difference);
}
static float tanh_adaa_bias(float current,float previous,float bias){
 float difference=current-previous;
 if(fabsf(difference)<1e-5f)return tanhf(.5f*(current+previous)+bias)-tanhf(bias);
 return (float)((tanh_integral(current+bias)-tanh_integral(previous+bias))/difference)-tanhf(bias);
}
static void effectReset(EffectState *e){
 memset(e,0,sizeof(*e));for(int i=0;i<8;i++)e->eq[i].b0=1;
}
static void effectCoefficients(EffectState*e,int kind,double rate){
 float *p=e->p;
 if(kind==10)e->coef[6]=1-exp(-1/(rate*.02));
 if((kind==10&&p[10]<=.5f)||kind==15||(kind==13&&p[10]>1.5f))rate/=(1 << (int)roundf((1-p[kind==10||kind==13?9:10])*5));
 if(kind==10){
  e->coef[7]=1-exp(-1/(rate*.02));
  // An octave-up read doubles input frequencies. Band-limit the wet pitch
  // history first so high harmonics do not fold back as dissonant aliases.
  float cutoff=fminf(p[6]*.5f,rate*.2f);
  coefficients(&e->eq[0],rate,cutoff,.7071068f,0,0);
  coefficients(&e->eq[1],rate,cutoff,.7071068f,0,0);
 }
 if(kind==1)coefficients(&e->eq[0],rate,p[0],p[1],0,0);
 if(kind==7)for(int b=0;b<8;b++)equalizer(&e->eq[b],rate,b,p[b*3],p[b*3+1],p[b*3+2]);
 if(kind==6){e->coef[0]=exp(-1000/(rate*p[1]));e->coef[1]=exp(-1000/(rate*p[2]));e->coef[2]=pow(10,p[0]/20);e->coef[3]=pow(10,p[6]/20);}
 if(kind==9)e->coef[0]=p[0]<=-96?0:pow(10,p[0]/20);
 if(kind==5)e->coef[0]=pow(10,p[3]/20);
 if(kind==8)e->coef[0]=1-exp(-1/(rate*.02));
 if(kind==11){e->coef[0]=1-exp(-TAU*p[1]/rate);e->coef[1]=1-exp(-TAU*p[2]/rate);e->coef[2]=pow(10,p[4]/20);e->coef[3]=1-exp(-1/(rate*.02));}
 if(kind==3){e->coef[0]=1-exp(-TAU*p[2]/rate);e->coef[1]=1-exp(-1/(rate*.02));}
 if(kind==16){e->coef[0]=1-exp(-TAU*p[4]/rate);e->coef[1]=1-exp(-TAU*p[5]/rate);}
 if(kind==17){
  e->coef[6]=1-exp(-1/(rate*.02));
  e->coef[0]=pow(10,p[0]/20);e->coef[5]=pow(10,p[8]/20);e->coef[4]=pow(10,p[9]/20);
  for(int i=1;i<=3;i++){float f=p[i==1?1:i==2?4:5],g=tanf(TAU*.5f*fminf(f,rate*.45f)/rate);e->coef[i]=g/(1+g);}
  Biquad shelf={0};equalizer(&shelf,rate,6,p[7],p[6],.707f);e->clipShelfTarget=shelf;
  // The Stage core interpolates these coefficients; legacy receives them now.
  if(p[10]<=.5f){e->eq[0].b0=shelf.b0;e->eq[0].b1=shelf.b1;e->eq[0].b2=shelf.b2;e->eq[0].a1=shelf.a1;e->eq[0].a2=shelf.a2;}
 }
 if(kind==12){e->coef[0]=pow(2,p[0]/12);e->coef[1]=1-exp(-1/(rate*.02));}
 if(kind==13||kind==15){e->coef[6]=1-exp(-TAU*5/rate);e->coef[7]=1-exp(-1/(rate*.02));}
 if(kind==10||kind==13||kind==15){int low=kind==10?5:3,tone=kind==10?6:4;e->coef[0]=1-exp(-TAU*p[low]/rate);e->coef[1]=1-exp(-TAU*p[tone]/rate);}
 if(kind==14){e->coef[0]=pow(10,p[5]/20);e->coef[1]=1-exp(-1/(rate*p[3]));}
}
static float shifted(SKSynth*s,EffectState*e,float *buffer,int pos,float ratio,double rate){
 float window=fminf(s->delayLength/4,rate*.06),phase=e->shiftPhase;
 phase+=(1-ratio)/window;phase-=floorf(phase);e->shiftPhase=phase;
 float phase2=phase+.5f;phase2-=floorf(phase2);
 float a=.5f-.5f*cosf(TAU*phase),b=1-a;
 return a*tap(buffer,pos,16+phase*window)+b*tap(buffer,pos,16+phase2*window);
}
// Stage Pitch uses the existing two-head, 60 ms window with cubic reads. The
// independent implementation changes no upstream code; pitch and amount are
// smoothed in the render path, and the heads reset when the core is selected.
static float shifted_stage(SKSynth*s,EffectState*e,float *buffer,int pos,float ratio,double rate){
 float window=fminf(s->delayLength/4,rate*.06),phase=e->shiftPhase;
 phase+=(1-ratio)/window;phase-=floorf(phase);e->shiftPhase=phase;
 float phase2=phase+.5f;phase2-=floorf(phase2);
 float a=.5f-.5f*cosf(TAU*phase),b=1-a;
 return a*tap_cubic(buffer,pos,16+phase*window)+b*tap_cubic(buffer,pos,16+phase2*window);
}
// Stage Shimmer separates the pitch source from the diffusion tank. The pitch
// shifter sees the direct signal, while room size, feedback, damping and
// diffusion only shape the wet network. Pitch quality therefore changes the
// shifter alone instead of downsampling the whole effect.
static float shimmer_stage_process(SKSynth*s,int l,int k,float x){
 EffectState*e=&s->effect[l][k];float *p=e->p,*buffer=s->delay[l][k];
 int pos=s->delayPosition[l][k];double rate=s->rate;float phase=s->fxPhase[l][k],dry=x;
 if(!e->shimmerStageReady){
  e->shimmerStageControl[0]=p[0];e->shimmerStageControl[1]=p[1];e->shimmerStageControl[2]=p[2];
  e->shimmerStageControl[3]=p[3];e->shimmerStageControl[4]=p[4];e->shimmerStageReady=1;
 }
 float smooth=e->coef[6];
 // Low Cut and Tone shape the tank and the output filters on this path too, so
 // they follow their parameters here as well; the legacy path smooths the same
 // two values. The Stage path runs at full rate, so coef[6] is its 20 ms step.
 e->shimmerControl[2]+=smooth*(e->coef[0]-e->shimmerControl[2]);
 e->shimmerControl[3]+=smooth*(e->coef[1]-e->shimmerControl[3]);
 e->shimmerStageControl[0]+=smooth*(p[0]-e->shimmerStageControl[0]);
 e->shimmerStageControl[1]+=smooth*(p[1]-e->shimmerStageControl[1]);
 e->shimmerStageControl[2]+=smooth*(p[2]-e->shimmerStageControl[2]);
 e->shimmerStageControl[3]+=smooth*(p[3]-e->shimmerStageControl[3]);
 e->shimmerStageControl[4]+=smooth*(p[4]-e->shimmerStageControl[4]);
 if(fabsf(p[0]-e->shimmerStageControl[0])<1e-5f)e->shimmerStageControl[0]=p[0];
 if(fabsf(p[1]-e->shimmerStageControl[1])<1e-5f)e->shimmerStageControl[1]=p[1];
 if(fabsf(p[2]-e->shimmerStageControl[2])<1e-5f)e->shimmerStageControl[2]=p[2];
 if(fabsf(p[3]-e->shimmerStageControl[3])<1e-5f)e->shimmerStageControl[3]=p[3];
 if(fabsf(p[4]-e->shimmerStageControl[4])<1e-5f)e->shimmerStageControl[4]=p[4];
 float amount=e->shimmerStageControl[0],feedback=e->shimmerStageControl[1];
 float size=e->shimmerStageControl[2],diffusion=e->shimmerStageControl[3];
 float modulation=e->shimmerStageControl[4];
 int capacity=s->delayLength/6,index=pos%capacity;
 float room=.035f+size*.13f,decay=.4f+size*7;
 SKShimmerPitch*shifter=atomic_load_explicit(&s->shimmer[l][k],memory_order_acquire);
 float pitch=sk_pitch_process(shifter,x,1 << (int)roundf((1-p[9])*5));
 float input=x*(1-amount)+pitch*amount,wet=0;
 const float spacing[4]={1,1.271f,1.617f,1.953f};
 for(int line=0;line<4;line++){
  float seconds=room*spacing[line]*(s->stereoSide?1.031f:1);
  float mod=sinf(phase+line*1.73f+s->stereoSide*.9f)*rate*.0007f*modulation;
  float*history=buffer+line*capacity;
  float delayed=tap_capacity(history,index,rate*seconds+mod,capacity);
  float loop=fminf(.985f,feedback*powf(.001f,seconds/decay));
  e->z[8+line]+=e->shimmerControl[3]*(delayed-e->z[8+line]);
  history[index]=input+loop*e->z[8+line];
  wet+=delayed*.25f;
 }
 for(int line=0;line<2;line++){
  float*history=buffer+(4+line)*capacity;
  float delayed=tap_capacity(history,index,rate*(line==0?.0071f:.0113f)*(s->stereoSide?1.07f:1),capacity);
  float a=diffusion*.7f,out=delayed-a*wet;history[index]=wet+a*out;wet=out;
 }
 e->z[0]+=e->shimmerControl[2]*(wet-e->z[0]);wet-=e->z[0];
 e->z[1]+=e->shimmerControl[3]*(wet-e->z[1]);wet=e->z[1];
 e->z[5]=wet;
 float y=dry*e->shimmerControl[0]+wet*e->shimmerControl[1];
 s->fxPhase[l][k]=fmod(phase+TAU*.3f/rate,TAU);return y;
}
// Chorus belongs before the reverb tank; keep the direct signal untouched.
static float cream_input(SKSynth*s,int l,int k,float input){
 EffectState*e=&s->effect[l][k];float*p=e->p;
 int pos=s->delayPosition[l][k];s->delay[l][k][pos]=input;
 if(p[5]>0&&p[6]>0){float offset=s->rate*(.015f+.010f*(.5f+.5f*sinf(s->fxPhase[l][k])));float mod=tap(s->delay[l][k],pos,offset);input=input*(1-p[5])+mod*p[5];}
 s->fxPhase[l][k]=fmod(s->fxPhase[l][k]+TAU*p[6]/s->rate,TAU);s->delayPosition[l][k]=next_delay_position(pos,s->delayLength);
 return input;
}
// Wet-only source core; the host retains independent additive Dry/Wet controls.
static float cream_output(SKSynth*s,int l,int k,float dry,float wet){
 EffectState*e=&s->effect[l][k];float*p=e->p;
 e->z[0]+=e->coef[0]*(wet-e->z[0]);wet-=e->z[0];e->z[1]+=e->coef[1]*(wet-e->z[1]);wet=e->z[1];
 return dry*p[7]+wet*p[8];
}
// Eight-line Householder FDN with four input allpasses. Mixing is orthogonal;
// damped per-line gains stay below unity. All histories are preallocated.
static void dense_prepare(EffectState*e,int kind,double rate,int capacity){
 DenseReverb*r=&e->reverb;float*p=e->p;
 if(r->ready && !memcmp(r->cache,p,12*sizeof(float)))return;
 int ambient=kind==15,profile=ambient?0:(int)roundf(p[10]);float size=p[ambient?1:0],reflect=p[2]/.95f;
 double wetRate=rate/(1 << (int)roundf((1-p[ambient?10:9])*5));
 float scale=profile==3 ? .28f+size*.45f:profile==4 ? .48f+size*.85f:profile==5 ? .70f+size*1.20f:.40f+size*.77f;
 // Acoustic room classes alter geometry as well as time. Ambient size is continuous.
 int room=(int)roundf(size*6);float shape=ambient?0:(room%3-1)*.065f;
 const float times[8]={.0191f,.0263f,.0347f,.0433f,.0569f,.0683f,.0839f,.1073f};
 float decayBase=ambient?1.2f:profile==3?.12f:profile==4?.35f:profile==5?.9f:.15f;
 float decayScale=ambient?4:profile==3?1.2f:profile==4?2.4f:profile==5?5.5f:1;
 float decay=decayBase+decayScale*reflect/(.03f+(1-reflect)*(1-reflect));
 float capacitySeconds=(capacity-2)/wetRate;
 for(int i=0;i<8;i++){
  float seconds=fminf(capacitySeconds,times[i]*scale*(1+shape*((i%3)-1)));
  r->offset[i]=seconds*wetRate;r->feedback[i]=fminf(.9999f,powf(.001f,seconds/decay));
  float rateControl=p[ambient?7:6];
  float movement=rateControl<=0?0:ambient?.35f+rateControl*.35f:profile>=3 ? .2f+rateControl*.25f:1;
  double step=TAU*(.071+i*.037)*movement/wetRate;
  r->stepSin[i]=sin(step);r->stepCos[i]=cos(step);
  if(!r->ready){r->oscSin[i]=sin(i*1.71);r->oscCos[i]=cos(i*1.71);}
 }
 if(!r->ready){r->damping[0]=e->coef[0];r->damping[1]=e->coef[1];r->mix[0]=p[ambient?8:7];r->mix[1]=p[ambient?9:8];}
 memcpy(r->cache,p,12*sizeof(float));r->ready=1;
}
static float dense_process(SKSynth*s,int l,int k,float x,float dry,double rate){
 EffectState*e=&s->effect[l][k];DenseReverb*r=&e->reverb;float*p=e->p;
 int ambient=s->fxKind[l][k]==15,profile=ambient?0:(int)roundf(p[10]),capacity=s->delayLength/14,pos=s->delayPosition[l][k]%capacity;
 float*buffer=s->delay[l][k];
 for(int i=0;i<2;i++)r->damping[i]+=e->coef[7]*(e->coef[i]-r->damping[i]);
 x+=r->crossInput;
 int prepos=s->predelayPosition[l][k];float pre=p[ambient?0:1];
 float input=pre>0?tap_capacity(s->predelay[l][k],prepos,rate*pre*.001f,s->predelayLength):x;
 s->predelay[l][k][prepos]=x;s->predelayPosition[l][k]=next_delay_position(prepos,s->predelayLength);
 // Low cut removes excitation mud; a separate gentle DC blocker acts in feedback.
 e->z[6]+=r->damping[0]*(input-e->z[6]);input-=e->z[6];
 float*chorus=buffer+12*capacity;chorus[pos]=input;
 float amount=p[ambient?6:5],hz=p[ambient?7:6],phase=s->fxPhase[l][k];
 if(amount>0 && hz>0)input=input*(1-amount)+amount*tap_capacity(chorus,pos,rate*(.016f+.006f*sinf(phase+s->stereoSide*.73f)),capacity);
 float early=0;float*earlyHistory=buffer+13*capacity;earlyHistory[pos]=input;
 for(int i=0;i<4;i++)early+=tap_capacity(earlyHistory,pos,rate*(.0037f+i*.0041f)*(.6f+p[ambient?1:0])*(1+s->stereoSide*.071f),capacity)*(i%2?-.18f:.23f);
 for(int i=0;i<4;i++){
  float*h=buffer+(8+i)*capacity,delayed=tap_capacity(h,pos,rate*(.0031f+i*.0023f)*(1+s->stereoSide*.031f),capacity);
  float out=delayed-.62f*input;h[pos]=input+.62f*out;input=out;
 }
 float v[8],sum=0,wet=0;
 for(int i=0;i<8;i++){
  double old=r->oscSin[i];r->oscSin[i]=old*r->stepCos[i]+r->oscCos[i]*r->stepSin[i];r->oscCos[i]=r->oscCos[i]*r->stepCos[i]-old*r->stepSin[i];
  float modulation=ambient?p[5]*rate*.00065f*r->oscSin[i]:profile>=3?p[5]*rate*(profile==5?.0012f:.00055f)*r->oscSin[i]:0;
  float delayed=tap_capacity(buffer+i*capacity,pos,r->offset[i]*(1+s->stereoSide*.013f)+modulation,capacity);
  r->low[i]+=r->damping[1]*(delayed-r->low[i]);
  r->dc[i]+=e->coef[6]*(r->low[i]-r->dc[i]);
  v[i]=(r->low[i]-r->dc[i])*r->feedback[i];sum+=v[i];
  wet+=delayed*(i%2?-.35355339f:.35355339f);
 }
 for(int i=0;i<8;i++){
  float value=input*(i%3==0?-.25f:.25f)+sum*.25f-v[i];
  buffer[i*capacity+pos]=fabsf(value)>8 ? 8*tanhf(value/8):value;
 }
 float earlyMix=ambient?.08f:profile==3?.72f:profile==4?.42f:profile==5?.18f:.5f;
 wet=wet*.7f+early*earlyMix;
 e->z[1]+=r->damping[1]*(wet-e->z[1]);wet=e->z[1];
 float slew=e->coef[7];r->mix[0]+=slew*(p[ambient?8:7]-r->mix[0]);r->mix[1]+=slew*(p[ambient?9:8]-r->mix[1]);
 e->z[5]=wet;s->fxPhase[l][k]=fmod(phase+TAU*hz/rate,TAU);s->delayPosition[l][k]=next_delay_position(pos,capacity);
 return dry*r->mix[0]+wet*r->mix[1];
}
static float effectProcess(SKSynth*s,int l,int k,float x){
 int kind=s->fxKind[l][k];EffectState*e=&s->effect[l][k];float *p=e->p,*buffer=s->delay[l][k],dry=x,y=x;
 int pos=s->delayPosition[l][k];double rate=s->rate;float phase=s->fxPhase[l][k];
 e->stereo=0;
 if(kind==10){
  if(!e->shimmerReady){e->shimmerControl[0]=p[7];e->shimmerControl[1]=p[8];e->shimmerControl[2]=e->coef[0];e->shimmerControl[3]=e->coef[1];e->shimmerReady=1;}
  e->shimmerControl[0]+=e->coef[6]*(p[7]-e->shimmerControl[0]);
  e->shimmerControl[1]+=e->coef[6]*(p[8]-e->shimmerControl[1]);
 }
 if((kind==10&&p[10]<=.5f)||kind==15||(kind==13&&p[10]>1.5f)){
  int divider=1 << (int)roundf((1-p[kind==10||kind==13?9:10])*5);
  e->z[3]+=x;e->z[4]+=1;
  if(e->z[4]<divider)return (kind==13&&p[10]>1.5f)||(kind==15&&p[11]>0) ? dry*e->reverb.mix[0]+e->z[5]*e->reverb.mix[1] : kind==10?dry*e->shimmerControl[0]+e->z[5]*e->shimmerControl[1]:dry*p[8]+e->z[5]*p[9];
  x=e->z[3]/e->z[4];e->z[3]=e->z[4]=0;rate/=divider;
 }
 if((kind==13&&p[10]>1.5f)||(kind==15&&p[11]>0))return dense_process(s,l,k,x,dry,rate);
 if(kind==13&&p[10]>0){float a=cream_input(s,l,k,x),b=a;SKCreamCoat*c=atomic_load_explicit(&s->cream[l][k],memory_order_acquire);if(!c)return x;sk_cream_frame(c,&a,&b);return cream_output(s,l,k,x,(a+b)*.5f);}
 if(!e->custom&&kind<=3){
  s->fxCurrent[l][k]+=(s->fxAmount[l][k]-s->fxCurrent[l][k])*.002f;float a=s->fxCurrent[l][k];
  if(kind==1){float c=.004f+a*a*.8f;s->tone[l][k]+=c*(x-s->tone[l][k]);return s->tone[l][k];}
  if(kind==2){s->fxPhase[l][k]=fmod(phase+TAU*3/rate,TAU);return x*(1-a*(.5f+.5f*sinf(phase)));}
  if(kind==3){int length=(int)fmin(s->delayLength,rate*.25);float t=buffer[pos];buffer[pos]=x+t*.3f;s->delayPosition[l][k]=(pos+1)%length;return x*(1-a*.5f)+t*a;}
 }
 switch(kind){
 case 1:y=p[0]>=20000?x:process(&e->eq[0],x);y=dry+(y-dry)*p[2];break;
 case 2:{float mod=.5f+.5f*sinf(phase);y=x*(1-p[0]*mod);y=dry+(y-dry)*p[2];e->stereo=p[3]*p[0]*sinf(phase)*.5f;s->fxPhase[l][k]=fmod(phase+TAU*p[1]/rate,TAU);break;}
 case 3:{
  // Tempo and subdivision changes move the read position. Stepping it in one
  // sample clicks (measured 5.3x the steady slope at 48 kHz), so overlap the
  // old and new taps for 20 ms. Both taps stay fixed during the fade, which
  // makes this a short crossfade rather than a pitch glide.
  float target=fminf(s->delayLength-2,rate*60/s->clockTempo*p[1]);
  if(!e->delayReady){e->delayPrevious=e->delayTarget=target;e->delayMix=1;e->delayReady=1;}
  else if(e->delayMix>=1&&fabsf(target-e->delayTarget)>1){e->delayPrevious=e->delayTarget;e->delayTarget=target;e->delayMix=0;}
  float t;
  if(e->delayMix<1){float a=p[4]>.5f?tap_cubic(buffer,pos,e->delayPrevious):tap(buffer,pos,e->delayPrevious),b=p[4]>.5f?tap_cubic(buffer,pos,e->delayTarget):tap(buffer,pos,e->delayTarget);t=a+(b-a)*e->delayMix;e->delayMix=fminf(1,e->delayMix+e->coef[1]);if(e->delayMix>=1)e->delayPrevious=e->delayTarget;}
  else t=p[4]>.5f?tap_cubic(buffer,pos,e->delayTarget):tap(buffer,pos,e->delayTarget);
  e->z[0]+=e->coef[0]*(t-e->z[0]);buffer[pos]=tanhf(x+e->z[0]*p[0]);y=x*(1-p[3])+e->z[0]*p[3];break;}
 case 4:{e->z[1]+=p[1]/rate;if(e->z[1]>=1){e->z[1]-=floorf(e->z[1]);float levels=powf(2,roundf(p[0])-1);e->z[0]=roundf(x*levels)/levels;}y=x+(e->z[0]-x)*p[2];break;}
 case 5:{
  float hz=p[0],depth=p[1],feedback=p[2],mix=p[4],wet;
  if(p[5]>.5f){
   // MIT DaisySP Chorus uses a triangle-modulated delay in the 0.1–8 ms
   // range. Stage Chorus adapts that foundation into two decorrelated voices
   // per stereo side; histories remain preallocated by the StageKeys engine.
   float side=s->stereoSide?1:0;
   float triA=2/3.14159265358979323846f*asinf(sinf(phase+side*1.57079632679f));
   float triB=2/3.14159265358979323846f*asinf(sinf(phase+2.09439510239f+side*.73f));
   float a=tap(buffer,pos,rate*(.00605f+.0055f*depth*triA));
   float b=tap(buffer,pos,rate*(.0081f+.0043f*depth*triB));
   wet=(a+b)*.5f;buffer[pos]=tanhf(x+wet*feedback*.85f);
  }else{
   float delay=rate*(.015f+.01f*depth*(.5f+.5f*sinf(phase)));
   wet=tap(buffer,pos,delay);buffer[pos]=tanhf(x+wet*feedback);
  }
  y=(x*(1-mix)+wet*mix)*e->coef[0];s->fxPhase[l][k]=fmod(phase+TAU*hz/rate,TAU);break;}
 case 8:{
  float hz=p[0],depth=p[1],feedback=p[2],mix=p[3];
  if(p[4]>.5f){
   // Stage Flanger. A fixed 1.5 ms reference tap feeds the dry side of the
   // comb while the wet tap is swept around it, so the relative delay crosses
   // zero without a non-causal read. Both taps use the qualified cubic
   // interpolator. A 20 ms smoother prevents control steps from zippering, and
   // the signed feedback write is soft-limited so either polarity remains
   // bounded. An engage smoother fades the comb in and out, keeping Mix 0 an
   // exact dry bypass without a step when the effect is engaged.
   float engageTarget=mix>0?1:0;
   // A reset or core change clears the delay history. Start disengaged so the
   // first render fades in from dry instead of briefly outputting cleared taps.
   if(!e->flangerReady){e->z[0]=hz;e->z[1]=depth;e->z[2]=feedback;e->z[3]=mix;e->z[4]=0;e->flangerReady=1;}
   float a=e->coef[0];
   e->z[0]+=a*(hz-e->z[0]);e->z[1]+=a*(depth-e->z[1]);e->z[2]+=a*(feedback-e->z[2]);e->z[3]+=a*(mix-e->z[3]);e->z[4]+=a*(engageTarget-e->z[4]);
   if(fabsf(hz-e->z[0])<1e-4f)e->z[0]=hz;
   if(fabsf(depth-e->z[1])<1e-4f)e->z[1]=depth;
   if(fabsf(feedback-e->z[2])<1e-4f)e->z[2]=feedback;
   if(fabsf(mix-e->z[3])<1e-4f)e->z[3]=mix;
   if(fabsf(engageTarget-e->z[4])<1e-4f)e->z[4]=engageTarget;
   float base=fminf((float)(s->delayLength-4),fmaxf(4,rate*.0015f));
   float sweep=base*fminf(1,fmaxf(0,e->z[1]));
   float lfo=sinf(phase+(s->stereoSide ? .5f*3.14159265358979323846f : 0.0f));
   float dryTap=tap_cubic(buffer,pos,base);
   float wet=tap_cubic(buffer,pos,fminf((float)(s->delayLength-4),fmaxf(2,base+sweep*lfo)));
   buffer[pos]=x+tanhf(wet*fminf(.95f,fmaxf(-.95f,e->z[2])));
   float m=fminf(1,fmaxf(0,e->z[3]));
   float engage=fminf(1,fmaxf(0,e->z[4]));
   float comb=dryTap*(1-m)+wet*m;
   y=engage<=0?x:x*(1-engage)+comb*engage;
  }else{
   float delay=rate*(.0005f+.004f*depth*(.5f+.5f*sinf(phase)));float t=tap(buffer,pos,delay);buffer[pos]=tanhf(x+t*feedback);y=x*(1-mix)+t*mix;
  }
  s->fxPhase[l][k]=fmod(phase+TAU*(p[4]>.5f ? e->z[0] : hz)/rate,TAU);break;}
 case 6:{float v=x*e->coef[2],level=fabsf(v),a=level>e->z[0]?e->coef[0]:e->coef[1];e->z[0]=a*e->z[0]+(1-a)*level;float db=20*log10f(fmaxf(1e-9,e->z[0]));float reduction=fmaxf(0,db-p[4])*(1-1/p[3]);y=(dry*(1-p[5])+v*powf(10,-reduction/20)*p[5])*e->coef[3];break;}
 case 7:for(int b=0;b<8;b++)y=process(&e->eq[b],y);break;
 case 9:y=x*e->coef[0];break;
 case 10:
  if(p[10]>.5f){y=shimmer_stage_process(s,l,k,x);break;}
  {
  // Diffuse the room before octave shifting. The pitch history contains only
  // the wet return, never the dry attack. All buffers are allocated off-thread.
  e->shimmerControl[2]+=e->coef[7]*(e->coef[0]-e->shimmerControl[2]);
  e->shimmerControl[3]+=e->coef[7]*(e->coef[1]-e->shimmerControl[3]);
  int capacity=s->delayLength/6,index=pos%capacity;
  float room=.035f+p[2]*.13f,decay=.4f+p[2]*7,wet=0;
  const float spacing[4]={1,1.271f,1.617f,1.953f};
  float pitch=e->z[6],recirculate=p[0]*p[1]*.65f;
  for(int line=0;line<4;line++){
   float seconds=room*spacing[line]*(s->stereoSide?1.031f:1);
   float mod=sinf(phase+line*1.73f+s->stereoSide*.9f)*rate*.0007f*p[4];
   float*history=buffer+line*capacity;
   float delayed=tap_capacity(history,index,rate*seconds+mod,capacity);
   float feedback=powf(.001f,seconds/decay);
   // Tone must absorb high-frequency energy on every trip through the
   // tank; filtering only the output leaves a bright ringing tail inside.
   e->z[8+line]+=e->shimmerControl[3]*(delayed-e->z[8+line]);
   history[index]=x+feedback*(e->z[8+line]*(1-recirculate)+pitch*recirculate);
   wet+=delayed*.25f;
  }
  for(int line=0;line<2;line++){
   float*history=buffer+(4+line)*capacity;
   float delayed=tap_capacity(history,index,rate*(line==0?.0071f:.0113f)*(s->stereoSide?1.07f:1),capacity);
   float a=p[3]*.7f,out=delayed-a*wet;history[index]=wet+a*out;wet=out;
  }
  // Frequency-tracked overlap/add avoids the periodic detuning of short
  // crossfaded grains. Its frame latency belongs only to the wet octave path.
  SKShimmerPitch*shifter=atomic_load_explicit(&s->shimmer[l][k],memory_order_acquire);
  pitch=sk_pitch_process(shifter,process(&e->eq[1],process(&e->eq[0],wet)),1 << (int)roundf((1-p[9])*5));e->z[6]=pitch;
  wet=wet*(1-p[0])+pitch*p[0];
  e->z[0]+=e->shimmerControl[2]*(wet-e->z[0]);wet-=e->z[0];e->z[1]+=e->shimmerControl[3]*(wet-e->z[1]);wet=e->z[1];
  e->z[5]=wet;y=dry*e->shimmerControl[0]+wet*e->shimmerControl[1];s->fxPhase[l][k]=fmod(phase+TAU*.3f/rate,TAU);break;}
 case 15:{
  // Independent modulated delay lines, with a separate pre-tank chorus.
  // Partitioned histories are allocated off-thread; the direct path is intact.
  int capacity=s->delayLength/7,index=pos%capacity;
  int prepos=s->predelayPosition[l][k];
  float input=p[0]>0?tap_capacity(s->predelay[l][k],prepos,rate*p[0]*.001f,s->predelayLength):x;
  s->predelay[l][k][prepos]=x;s->predelayPosition[l][k]=next_delay_position(prepos,s->predelayLength);
  float*chorus=buffer+6*capacity;chorus[index]=input;
  if(p[6]>0&&p[7]>0){float seconds=.015f+.010f*(.5f+.5f*sinf(phase));input=input*(1-p[6])+tap_capacity(chorus,index,seconds*rate,capacity)*p[6];}
  const float spacing[4]={1,1.271f,1.617f,1.953f};
  float room=.025f+p[1]*.10f,decay=.5f+30*p[2]*p[2],wet=0;
  for(int line=0;line<4;line++){
   float seconds=room*spacing[line]*(s->stereoSide?1.019f:1);
   float modulation=sinf(phase*(.37f+line*.173f)+line*1.73f+s->stereoSide*.91f)*p[5]*rate*.002f;
   float*history=buffer+line*capacity;
   float delayed=tap_capacity(history,index,seconds*rate+modulation,capacity);
   float feedback=fminf(.9995f,powf(.001f,seconds/decay));
   history[index]=input+delayed*feedback;wet+=delayed*.25f;
  }
  for(int line=0;line<2;line++){
   float*history=buffer+(4+line)*capacity;
   float delayed=tap_capacity(history,index,rate*(line==0?.0071f:.0113f)*(s->stereoSide?1.07f:1),capacity);
   float a=.65f,out=delayed-a*wet;history[index]=wet+a*out;wet=out;
  }
  e->z[0]+=e->coef[0]*(wet-e->z[0]);wet-=e->z[0];e->z[1]+=e->coef[1]*(wet-e->z[1]);wet=e->z[1];
  e->z[5]=wet;y=dry*p[8]+wet*p[9];s->fxPhase[l][k]=fmod(phase+TAU*p[7]/rate,TAU);break;}
 case 13:{
  float size=kind==10?p[2]:kind==13?p[0]:p[1],feedback=kind==10?p[1]:p[2];float predelay=kind==13?p[1]:kind==15?p[0]:0;
  float modulation=kind==10?p[4]:kind==13?p[5]:p[6];float hz=kind==10?.3f:kind==13?p[6]:p[7];
  float base=rate*(.027f+size*.13f)*(kind==13 && s->stereoSide ? 1.037f:1),mod=sinf(phase)*rate*.001f*modulation;
  float first=tap(buffer,pos,base+mod);
  float wet;
  if(kind==13) {
   float dense=(first+tap(buffer,pos,base*1.31f-mod)+tap(buffer,pos,base*1.73f+mod)+tap(buffer,pos,base*2.17f-mod))*.25f;
   wet=first+(dense-first)*p[9];
  } else {wet=(first+tap(buffer,pos,base*1.31f-mod)+tap(buffer,pos,base*1.73f+mod)+tap(buffer,pos,base*2.17f-mod))*.25f;}
  if(kind==10){float pitch=shifted(s,e,buffer,pos,2,rate);wet=wet*(1-p[0]) + pitch*p[0];}
  if(kind==15){float pitch=shifted(s,e,buffer,pos,1+.015f*p[5]*sinf(phase*.37f),rate);wet=wet*(1-p[5]*.25f)+pitch*p[5]*.25f;}
  e->z[0]+=e->coef[0]*(wet-e->z[0]);wet-=e->z[0];e->z[1]+=e->coef[1]*(wet-e->z[1]);wet=e->z[1];
  if(kind==10){float a=p[3]*.65f,ap=-a*wet+e->z[2];e->z[2]=wet+a*ap;wet=ap;}
  int prepos=s->predelayPosition[l][k];
  float input=predelay>0?tap_capacity(s->predelay[l][k],prepos,rate*predelay*.001f,s->predelayLength):x;
  s->predelay[l][k][prepos]=x;s->predelayPosition[l][k]=next_delay_position(prepos,s->predelayLength);
  // A single bounded feedback tank with four decorrelated taps. Independent algorithm.
  buffer[pos]=input+wet*feedback*.94f;
  int di=kind==10?7:kind==13?7:8,wi=di+1;if(kind==10)e->z[5]=wet;y=dry*p[di]+wet*p[wi];s->fxPhase[l][k]=fmod(phase+TAU*hz/rate,TAU);break;}
 case 11:{
  if(p[5]>.5f){
   // Stage Overdrive is an independent ADAA tanh core. Drive, low cut, tone,
   // mix and output gain are smoothed together; the direct path is untouched
   // until the wet mix. z[11] is the stage-ready marker, cleared with z.
   if(e->z[11]<.5f){e->z[3]=p[0];e->z[4]=p[1];e->z[5]=p[2];e->z[6]=p[3];e->z[7]=powf(10,p[4]/20);e->z[2]=0;e->z[11]=1;}
   float smooth=e->coef[3],targetGain=powf(10,p[4]/20);
   e->z[3]+=smooth*(p[0]-e->z[3]);e->z[4]+=smooth*(p[1]-e->z[4]);e->z[5]+=smooth*(p[2]-e->z[5]);
   e->z[6]+=smooth*(p[3]-e->z[6]);e->z[7]+=smooth*(targetGain-e->z[7]);
   if(fabsf(p[0]-e->z[3])<1e-4f)e->z[3]=p[0];
   if(fabsf(p[1]-e->z[4])<1e-4f)e->z[4]=p[1];
   if(fabsf(p[2]-e->z[5])<1e-4f)e->z[5]=p[2];
   if(fabsf(p[3]-e->z[6])<1e-4f)e->z[6]=p[3];
   if(fabsf(targetGain-e->z[7])<1e-4f)e->z[7]=targetGain;
   float lc=1-exp(-TAU*fminf(800,fmaxf(20,e->z[4]))/rate);
   e->z[0]+=lc*(x-e->z[0]);float pre=(x-e->z[0])*(1+30*e->z[3]);
   float shaped=tanh_adaa(pre,e->z[2])/tanhf(1+30*e->z[3]);e->z[2]=pre;
   float tc=1-exp(-TAU*fminf(rate*.45f,fmaxf(600,e->z[5]))/rate);
   e->z[1]+=tc*(shaped-e->z[1]);
   float mix=fminf(1,fmaxf(0,e->z[6]));y=(x*(1-mix)+e->z[1]*mix)*e->z[7];
  }else{
   e->z[0]+=e->coef[0]*(x-e->z[0]);float v=x-e->z[0],drive=1+p[0]*30;v=tanhf(v*drive)/tanhf(drive);e->z[1]+=e->coef[1]*(v-e->z[1]);y=(x*(1-p[3])+e->z[1]*p[3])*e->coef[2];
  }
  break;}
 case 12:
  buffer[pos]=x;
  if(p[2]>.5f){
   // Smooth pitch and amount over 20 ms. Pitch 0 or Amount 0 is exact dry;
   // a change to either target fades to dry instead of hard-switching.
   if(e->z[11]<.5f){e->z[5]=e->coef[0];e->z[6]=p[0]==0?0:p[1];e->shiftPhase=0;e->z[11]=1;}
   float smooth=e->coef[1],target=p[0]==0?0:p[1];
   e->z[5]+=smooth*(e->coef[0]-e->z[5]);
   e->z[6]+=smooth*(target-e->z[6]);
   if(fabsf(e->coef[0]-e->z[5])<1e-5f)e->z[5]=e->coef[0];
   if(fabsf(target-e->z[6])<1e-5f)e->z[6]=target;
   y=e->z[6]<1e-6f?x:x*(1-e->z[6])+shifted_stage(s,e,buffer,pos,e->z[5],rate)*e->z[6];
  }else y=p[0]==0?x:x*(1-p[1])+shifted(s,e,buffer,pos,e->coef[0],rate)*p[1];
  break;
 case 16:{
  int prepos=s->predelayPosition[l][k];
  float input=p[0]>0?tap_capacity(s->predelay[l][k],prepos,rate*p[0]*.001f,s->predelayLength):x;
  s->predelay[l][k][prepos]=x;s->predelayPosition[l][k]=next_delay_position(prepos,s->predelayLength);
  int capacity=s->delayLength/8,index=pos%capacity;float wet=0;
  const float spacing[4]={.73f,.89f,1.07f,1.19f};
  float room=.025f+p[2]*.0003f,decay=(.2f+p[3]*8+p[1]*4)*1.04f;
  float angle=phase+s->stereoSide*p[8]*TAU/360;
  for(int line=0;line<4;line++){
   float seconds=room*spacing[line]*(s->stereoSide?1.013f:1),offset=seconds*rate;
   offset+=sinf(angle+line)*p[7]*rate*.0015f;
   float tail=tap_capacity(buffer+line*capacity,index,offset,capacity);
   float feedback=fminf(.985f,powf(.001f,seconds/decay));
   // Absorb high frequencies on successive late-tank trips; an output
   // filter alone cannot reproduce the source's frequency-dependent decay.
   e->z[8+line]+=e->coef[1]*(tail-e->z[8+line]);
   buffer[line*capacity+index]=input*.35f+(tail*.8f+e->z[8+line]*.2f)*feedback;wet+=tail*.25f;
  }
  // Short reflection paths build the room response before the late tank fills.
  // Separate delay partitions keep their decay independent of the long tail.
  float early=0,earlyDecay=decay*(.5f+.2f*p[3]+.1f*p[1]);
  for(int line=0;line<2;line++){
   float seconds=room*(line==0?.47f:.61f)*(s->stereoSide?1.017f:1);
   float*reflection=buffer+(6+line)*capacity;
   float delayed=tap_capacity(reflection,index,seconds*rate,capacity);
   reflection[index]=input+delayed*powf(.001f,seconds/earlyDecay);
   early+=delayed*.5f;
  }
  wet+=early*p[1]*.8f;
  float diffusion=.15f+.55f*p[3];
  for(int stage=0;stage<2;stage++){
   float*line=buffer+(4+stage)*capacity;
   float delayed=tap_capacity(line,index,rate*(stage==0?.0053f:.0017f),capacity);
   float ap=delayed-diffusion*wet;line[index]=wet+diffusion*ap;wet=ap;
  }
  e->z[0]+=e->coef[0]*(wet-e->z[0]);wet-=e->z[0];e->z[1]+=e->coef[1]*(wet-e->z[1]);wet=e->z[1];
  y=x*p[9]+wet*p[10];s->fxPhase[l][k]=fmod(phase+TAU*p[6]/rate,TAU);break;
 }
 case 17:{
  if(p[10]>.5f){
   // Stage Clip smooths every audible control, including the clip and sum
   // filters and shelf coefficients, while retaining the independent ADAA
   // soft-clip curve. z[11] is the stage-ready marker, cleared with z.
   if(e->z[11]<.5f){
    e->clipStageControl[0]=e->coef[0];e->clipStageControl[1]=e->coef[5];e->clipStageControl[2]=e->coef[4];
    e->clipStageControl[3]=p[2];e->clipStageControl[4]=p[3];e->clipStageControl[5]=e->coef[1];
    e->clipStageControl[6]=e->coef[2];e->clipStageControl[7]=e->coef[3];
    e->eq[0].b0=e->clipShelfTarget.b0;e->eq[0].b1=e->clipShelfTarget.b1;e->eq[0].b2=e->clipShelfTarget.b2;
    e->eq[0].a1=e->clipShelfTarget.a1;e->eq[0].a2=e->clipShelfTarget.a2;e->eq[0].z1=e->eq[0].z2=0;
    e->z[0]=e->z[1]=e->z[2]=e->z[3]=0;e->z[11]=1;
   }
   float smooth=e->coef[6];
   e->clipStageControl[0]+=smooth*(e->coef[0]-e->clipStageControl[0]);
   e->clipStageControl[1]+=smooth*(e->coef[5]-e->clipStageControl[1]);
   e->clipStageControl[2]+=smooth*(e->coef[4]-e->clipStageControl[2]);
   e->clipStageControl[3]+=smooth*(p[2]-e->clipStageControl[3]);
   e->clipStageControl[4]+=smooth*(p[3]-e->clipStageControl[4]);
   e->clipStageControl[5]+=smooth*(e->coef[1]-e->clipStageControl[5]);
   e->clipStageControl[6]+=smooth*(e->coef[2]-e->clipStageControl[6]);
   e->clipStageControl[7]+=smooth*(e->coef[3]-e->clipStageControl[7]);
   if(fabsf(e->coef[0]-e->clipStageControl[0])<1e-5f)e->clipStageControl[0]=e->coef[0];
   if(fabsf(e->coef[5]-e->clipStageControl[1])<1e-5f)e->clipStageControl[1]=e->coef[5];
   if(fabsf(e->coef[4]-e->clipStageControl[2])<1e-5f)e->clipStageControl[2]=e->coef[4];
   if(fabsf(p[2]-e->clipStageControl[3])<1e-4f)e->clipStageControl[3]=p[2];
   if(fabsf(p[3]-e->clipStageControl[4])<1e-5f)e->clipStageControl[4]=p[3];
   if(fabsf(e->coef[1]-e->clipStageControl[5])<1e-6f)e->clipStageControl[5]=e->coef[1];
   if(fabsf(e->coef[2]-e->clipStageControl[6])<1e-6f)e->clipStageControl[6]=e->coef[2];
   if(fabsf(e->coef[3]-e->clipStageControl[7])<1e-6f)e->clipStageControl[7]=e->coef[3];
   e->eq[0].b0+=smooth*(e->clipShelfTarget.b0-e->eq[0].b0);e->eq[0].b1+=smooth*(e->clipShelfTarget.b1-e->eq[0].b1);
   e->eq[0].b2+=smooth*(e->clipShelfTarget.b2-e->eq[0].b2);e->eq[0].a1+=smooth*(e->clipShelfTarget.a1-e->eq[0].a1);
   e->eq[0].a2+=smooth*(e->clipShelfTarget.a2-e->eq[0].a2);
   if(fabsf(e->clipShelfTarget.b0-e->eq[0].b0)<1e-6f)e->eq[0].b0=e->clipShelfTarget.b0;
   if(fabsf(e->clipShelfTarget.b1-e->eq[0].b1)<1e-6f)e->eq[0].b1=e->clipShelfTarget.b1;
   if(fabsf(e->clipShelfTarget.b2-e->eq[0].b2)<1e-6f)e->eq[0].b2=e->clipShelfTarget.b2;
   if(fabsf(e->clipShelfTarget.a1-e->eq[0].a1)<1e-6f)e->eq[0].a1=e->clipShelfTarget.a1;
   if(fabsf(e->clipShelfTarget.a2-e->eq[0].a2)<1e-6f)e->eq[0].a2=e->clipShelfTarget.a2;
   float input=x*e->clipStageControl[1],amplified=input*e->clipStageControl[0];
   float v=(amplified-e->z[0])*e->clipStageControl[5],low=v+e->z[0];e->z[0]=low+v;
   float signal=amplified-low,clipped=tanh_adaa_bias(signal,e->z[3],e->clipStageControl[3]*.01f);e->z[3]=signal;
   v=(clipped-e->z[1])*e->clipStageControl[6];low=v+e->z[1];e->z[1]=low+v;
   float mixed=input*(1-e->clipStageControl[4])+low*e->clipStageControl[4];
   v=(mixed-e->z[2])*e->clipStageControl[7];low=v+e->z[2];e->z[2]=low+v;
   y=process(&e->eq[0],low)*e->clipStageControl[2];
  }else{
   // Keep smoothing state precise: float increments can round to zero before
   // reaching the target, leaving a persistent gain error after automation.
   if(!e->clipReady){e->clipControl[0]=e->coef[5];e->clipControl[1]=e->coef[4];e->clipControl[2]=p[3];e->clipReady=1;}
   e->clipControl[0]+=e->coef[6]*(e->coef[5]-e->clipControl[0]);
   e->clipControl[1]+=e->coef[6]*(e->coef[4]-e->clipControl[1]);
   e->clipControl[2]+=e->coef[6]*(p[3]-e->clipControl[2]);
   float input=x*e->clipControl[0],amplified=input*e->coef[0];
   float v=(amplified-e->z[0])*e->coef[1],low=v+e->z[0];e->z[0]=low+v;
   float bias=p[2]*.01f,signal=amplified-low;
   // Antiderivative antialiasing of the independent soft clipper. The divided
   // difference integrates the transfer curve between samples without resampling.
   float previous=e->z[3],difference=signal-previous,clipped;
   if(fabsf(difference)<.0001f)clipped=tanhf((signal+previous)*.5f+bias)-tanhf(bias);
   else {float a=signal+bias,b=previous+bias;
    double fa=fabs((double)a)+log1p(exp(-2*fabs((double)a))),fb=fabs((double)b)+log1p(exp(-2*fabs((double)b)));
    clipped=(fa-fb)/difference-tanhf(bias);
   }
   e->z[3]=signal;
   v=(clipped-e->z[1])*e->coef[2];low=v+e->z[1];e->z[1]=low+v;
   float mixed=input*(1-e->clipControl[2])+low*e->clipControl[2];
   v=(mixed-e->z[2])*e->coef[3];low=v+e->z[2];e->z[2]=low+v;
   y=process(&e->eq[0],low)*e->clipControl[1];
  }
  break;
 }
 case 14:{float target=p[0]<.5f?0:p[0]<1.5f?p[1]/60:p[2]/60;e->z[0]+=(target-e->z[0])*e->coef[1];s->fxPhase[l][k]=fmod(phase+TAU*e->z[0]/rate,TAU);float doppler=rate*(.002f+.0015f*(p[7]/100)*sinf(phase));buffer[pos]=x;float body=tap(buffer,pos,doppler);float driven=tanhf(body*(1+p[4]*12));float ambience=tap(buffer,pos,rate*(.02f+.15f*p[9]));float amp=.72f+.28f*cosf(phase)*(1-p[6]*.5f);y=(driven*amp+ambience*p[11]*.4f)*e->coef[0];e->stereo=sinf(phase)*fminf(1,p[8]/200)*p[10];break;}
 default:break;
 }
 s->delayPosition[l][k]=next_delay_position(pos,s->delayLength);
 if(!isfinite(y)){y=0;memset(e->z,0,sizeof(e->z));memset(&e->reverb,0,sizeof(e->reverb));}
 return y;
}

void sk_imported_delay(SKSynth*s,int slot,int enabled,float leftSeconds,float rightSeconds,int pingPong,float lowCut,float highCut){
 if(slot>=0&&slot<3&&isfinite(leftSeconds)&&isfinite(rightSeconds)&&isfinite(lowCut)&&isfinite(highCut))enqueue(s,(Command){.kind=19,.key=slot,.instrument=enabled,.value=leftSeconds,.a=rightSeconds,.b=pingPong?1:0,.d=lowCut,.seconds=highCut});
}
void sk_imported_delay_channel(SKSynth*s,int slot,int enabled,float feedback,float crossFeedback,float mix,int input){
 if(slot>=0&&slot<3&&isfinite(feedback)&&isfinite(crossFeedback)&&isfinite(mix))enqueue(s,(Command){.kind=21,.key=slot,.instrument=enabled,.value=feedback,.a=crossFeedback,.b=mix,.d=input});
}
void sk_imported_delay_levels(SKSynth*s,int slot,int enabled,float dry,float wet){
 if(slot>=0&&slot<3&&isfinite(dry)&&isfinite(wet))enqueue(s,(Command){.kind=23,.key=slot,.instrument=enabled,.value=dry,.a=wet});
}
void sk_effect_parameter(SKSynth*s,int l,int slot,int index,float value){if(l>=0&&l<BUSES&&slot>=0&&slot<3&&index>=0&&index<32&&isfinite(value))enqueue(s,(Command){.kind=17,.layer=l,.key=slot,.pitch=index,.value=value});}
static void commands(SKSynth *s) {
 unsigned r=atomic_load_explicit(&s->read,memory_order_relaxed);
 unsigned w=atomic_load_explicit(&s->write,memory_order_acquire);
 if(atomic_exchange(&s->emergency,0)){
  memset(s->voices,0,sizeof(s->voices));for(int dl=0;dl<BUSES;dl++)for(int dk=0;dk<3;dk++)clear_active_delay(s,dl,dk);memset(s->tone,0,sizeof(s->tone));for(int el=0;el<BUSES;el++)for(int ek=0;ek<3;ek++){EffectState*e=&s->effect[el][ek];memset(e->z,0,sizeof(e->z));memset(&e->reverb,0,sizeof(e->reverb));e->shiftPhase=e->stereo=0;e->flangerReady=0;e->shimmerReady=e->shimmerStageReady=0;s->delayPosition[el][ek]=0;s->fxPhase[el][ek]=0;for(int eb=0;eb<8;eb++)e->eq[eb].z1=e->eq[eb].z2=0;}for(int l=0;l<BUSES;l++){s->filter[l].z1=s->filter[l].z2=0;s->detector[l]=0;for(int k=0;k<8;k++)s->eq[l][k].z1=s->eq[l][k].z2=0;}s->sustain=0;
  atomic_store_explicit(&s->read,w,memory_order_release);return;
 }
 while(r!=w){Command c=s->queue[r];
  if(c.kind==1){
   int selected=-1,count=0,oldest=-1;double age=-1;float quietest=2;
   for(int i=0;i<VOICES;i++)if(s->voices[i].active&&s->voices[i].layer==c.layer){count++;if(s->voices[i].age>age){age=s->voices[i].age;oldest=i;}}
   if(count>=s->voiceLimit[c.layer])selected=oldest;
   if(selected<0)for(int i=0;i<VOICES;i++){if(!s->voices[i].active){selected=i;break;} if(s->voices[i].env<quietest){quietest=s->voices[i].env;selected=i;}}
   s->voices[selected]=(Voice){.active=1,.key=c.key,.instrument=c.instrument,.layer=c.layer,.held=1,.step=TAU*440*pow(2,(c.pitch-69)/12.0)/s->rate,.velocity=c.value};
  }else if(c.kind==2){for(int i=0;i<VOICES;i++)if(s->voices[i].active&&s->voices[i].key==c.key){s->voices[i].held=0;if(!s->sustain||c.key>=256||s->blockSustain[s->voices[i].layer])s->voices[i].releasing=1;}}
  else if(c.kind==3){int l=c.layer;s->target[l]=c.value;s->remaining[l]=(unsigned)(s->rate*c.seconds);if(!s->remaining[l])s->gain[l]=c.value;else s->delta[l]=(c.value-s->gain[l])/s->remaining[l];}
  else if(c.kind==4){s->sustain=c.value>0;if(!s->sustain)for(int i=0;i<VOICES;i++)if(!s->voices[i].held)s->voices[i].releasing=1;}
  else if(c.kind==5){int l=c.layer,k=c.key;if(s->fxKind[l][k]!=c.instrument){s->tone[l][k]=0;clear_delay(s,l,k);s->delayPosition[l][k]=0;s->fxPhase[l][k]=0;effectReset(&s->effect[l][k]);memcpy(s->effect[l][k].p,effectDefault[c.instrument],sizeof(s->effect[l][k].p));effectCoefficients(&s->effect[l][k],c.instrument,s->rate);}s->fxKind[l][k]=c.instrument;s->fxAmount[l][k]=c.value;}
  else if(c.kind==6)s->pan[c.layer]=c.value;
  else if(c.kind==7){s->blockSustain[c.layer]=c.value>0;if(c.value>0)for(int i=0;i<VOICES;i++)if(s->voices[i].layer==c.layer&&!s->voices[i].held)s->voices[i].releasing=1;}
  else if(c.kind==8){s->clockTempo=c.value;}
  else if(c.kind==9){memset(s->voices,0,sizeof(s->voices));for(int dl=0;dl<BUSES;dl++)for(int dk=0;dk<3;dk++)clear_active_delay(s,dl,dk);memset(s->tone,0,sizeof(s->tone));for(int el=0;el<BUSES;el++)for(int ek=0;ek<3;ek++){EffectState*e=&s->effect[el][ek];memset(e->z,0,sizeof(e->z));memset(&e->reverb,0,sizeof(e->reverb));e->shiftPhase=e->stereo=0;e->flangerReady=0;e->shimmerReady=e->shimmerStageReady=0;s->delayPosition[el][ek]=0;s->fxPhase[el][ek]=0;for(int eb=0;eb<8;eb++)e->eq[eb].z1=e->eq[eb].z2=0;}for(int l=0;l<BUSES;l++){s->filter[l].z1=s->filter[l].z2=0;s->detector[l]=0;for(int k=0;k<8;k++)s->eq[l][k].z1=s->eq[l][k].z2=0;}s->sustain=0;}
  else if(c.kind==10){s->customEnvelope[c.layer]=1;s->adsr[c.layer][0]=c.value;s->adsr[c.layer][1]=c.seconds;s->adsr[c.layer][2]=c.a;s->adsr[c.layer][3]=c.b;}
  else if(c.kind==11){s->voiceLimit[c.layer]=c.key;int count=0;for(int i=0;i<VOICES;i++)if(s->voices[i].active&&s->voices[i].layer==c.layer&&++count>c.key)s->voices[i].active=0;}
  else if(c.kind==12)s->preGain[c.layer]=c.value;
  else if(c.kind==13){s->cutoff[c.layer]=c.value;coefficients(&s->filter[c.layer],s->rate,c.value,c.a,0,0);}
  else if(c.kind==14)equalizer(&s->eq[c.layer][c.key],s->rate,c.key,c.value,c.a,c.b);
  else if(c.kind==15){int l=c.layer,wasEnabled=s->compressEnabled[l];s->compressEnabled[l]=c.key;s->threshold[l]=c.value;s->ratio[l]=c.seconds;s->compAttack[l]=exp(-1/(s->rate*c.a));s->compRelease[l]=exp(-1/(s->rate*c.b));s->makeup[l]=c.d;
   // Bypass must not store gain reduction. A compressor switched off and back
   // on otherwise starts from the last captured level and ducks the first notes
   // for the whole release time.
   if(!c.key||!wasEnabled)s->detector[l]=0;
  }
  else if(c.kind==22){for(int i=0;i<VOICES;i++)if(s->voices[i].layer==c.layer){s->voices[i].held=0;s->voices[i].releasing=1;}}
  else if(c.kind==18){int l=c.layer;for(int i=0;i<VOICES;i++)if(s->voices[i].layer==l)s->voices[i].active=0;for(int dk=0;dk<3;dk++)clear_active_delay(s,l,dk);memset(s->tone[l],0,sizeof(s->tone[l]));s->filter[l].z1=s->filter[l].z2=s->detector[l]=0;for(int k=0;k<3;k++){EffectState*e=&s->effect[l][k];memset(e->z,0,sizeof(e->z));memset(&e->reverb,0,sizeof(e->reverb));e->shiftPhase=e->stereo=0;e->flangerReady=0;s->delayPosition[l][k]=0;s->fxPhase[l][k]=0;for(int b=0;b<8;b++)e->eq[b].z1=e->eq[b].z2=0;}for(int b=0;b<8;b++)s->eq[l][b].z1=s->eq[l][b].z2=0;}
  else if(c.kind==16){for(int i=0;i<VOICES;i++)if(s->voices[i].active&&s->voices[i].layer==c.layer&&s->voices[i].key==c.key){s->voices[i].held=0;if(c.instrument||!s->sustain||s->blockSustain[c.layer])s->voices[i].releasing=1;}}
  else if(c.kind==20){s->compressorInput[c.layer]=powf(10,c.value/20);s->compressorWet[c.layer]=c.a;}
  else if(c.kind==21){EffectState*e=&s->effect[0][c.key];e->p[30]=c.instrument?1:0;e->p[4]=bounded(c.value,-.95f,.95f);e->p[5]=bounded(c.a,-(.95f-fabsf(e->p[4])),.95f-fabsf(e->p[4]));e->p[6]=bounded(c.b,0,1);e->p[7]=bounded(c.d,0,4);}
  else if(c.kind==19){EffectState*e=&s->effect[0][c.key];e->p[24]=c.instrument?1:0;e->p[25]=bounded(c.value,.001f,16);e->p[26]=bounded(c.a,.001f,16);e->p[27]=c.b;e->p[28]=bounded(c.d,20,20000);e->p[29]=bounded(c.seconds,e->p[28],20000);e->coef[4]=1-exp(-TAU*e->p[28]/s->rate);e->coef[5]=1-exp(-TAU*e->p[29]/s->rate);}
  else if(c.kind==23){EffectState*e=&s->effect[0][c.key];int ready=e->p[31]>0;e->p[31]=c.instrument?1:0;e->p[8]=bounded(c.value,0,1);e->p[9]=bounded(c.a,0,1);e->coef[6]=1-exp(-1/(.02*s->rate));if(!ready){e->delayLevels[0]=e->p[8];e->delayLevels[1]=e->p[9];}}
  else if(c.kind==17){int kind=s->fxKind[c.layer][c.key];if(c.pitch<effectCount[kind]){EffectState*e=&s->effect[c.layer][c.key];e->custom=1;
   if(((kind==3&&c.pitch==4)||(kind==5&&c.pitch==5)||(kind==8&&c.pitch==4)||(kind==10&&c.pitch==10)||(kind==11&&c.pitch==5)||(kind==12&&c.pitch==2)||(kind==13&&c.pitch==10)||(kind==15&&c.pitch==11)||(kind==17&&c.pitch==10))&&e->p[c.pitch]!=c.value){clear_delay(s,c.layer,c.key);memset(e->z,0,sizeof(e->z));memset(&e->reverb,0,sizeof(e->reverb));s->delayPosition[c.layer][c.key]=0;s->fxPhase[c.layer][c.key]=0;if(kind==8)e->flangerReady=0;if(kind==17){e->clipReady=0;e->eq[0].z1=e->eq[0].z2=0;}if(kind==12)e->shiftPhase=0;if(kind==10){e->shimmerReady=0;e->shimmerStageReady=0;}}
   e->p[c.pitch]=bounded(c.value,effectMin[kind][c.pitch],effectMax[kind][c.pitch]);effectCoefficients(e,kind,s->rate);}}
  r=(r+1)%QUEUE;
 }
 // Cache coefficients once per block, never allocate from the render callback.
 for(int l=0;l<BUSES;l++)for(int k=0;k<3;k++)if(s->fxKind[l][k]==13&&s->effect[l][k].p[10]>0&&s->effect[l][k].p[10]<1.5f){SKCreamCoat*c=atomic_load_explicit(&s->cream[l][k],memory_order_acquire);float*p=s->effect[l][k].p;if(c)sk_cream_configure(c,p[0],p[2],p[9],p[1]/200);}
 for(int l=0;l<BUSES;l++)for(int k=0;k<3;k++){int kind=s->fxKind[l][k];EffectState*e=&s->effect[l][k];if((kind==13&&e->p[10]>1.5f)||(kind==15&&e->p[11]>0))dense_prepare(e,kind,s->rate,s->delayLength/14);}
 atomic_store_explicit(&s->read,r,memory_order_release);
}
void sk_process_effects(SKSynth*s,float*audio,uint32_t frames){
 commands(s);
 for(uint32_t n=0;n<frames;n++){
  float x=isfinite(audio[n])?audio[n]:0;
  for(int k=0;k<3;k++)if(s->fxKind[0][k])x=effectProcess(s,0,k,x);
  audio[n]=isfinite(x)?fminf(16,fmaxf(-16,x)):0;
 }
}
// Imported stereo delays share feedback between the two render-owned states.
// No allocation or Swift calls occur inside the render loop.
void sk_process_effects_stereo(SKSynth*l,SKSynth*r,float*left,float*right,uint32_t frames){
 commands(l);commands(r);
 l->stereoSide=0;r->stereoSide=1;
 for(int k=0;k<3;k++){
  if(frames&&l->fxKind[0][k]==3&&l->effect[0][k].p[24]>0&&!r->fxKind[0][k])r->sharedDelayHistory[k]=1;
 }
 for(uint32_t n=0;n<frames;n++){
  float x=isfinite(left[n])?left[n]:0,y=isfinite(right[n])?right[n]:0;
  for(int k=0;k<3;k++){
   EffectState*a=&l->effect[0][k],*b=&r->effect[0][k];
   if(l->fxKind[0][k]==13&&a->p[10]>0&&a->p[10]<1.5f){
    SKCreamCoat*c=atomic_load_explicit(&l->cream[0][k],memory_order_acquire);
    if(c){float wl=cream_input(l,0,k,x),wr=cream_input(r,0,k,y);sk_cream_frame(c,&wl,&wr);x=cream_output(l,0,k,x,wl);y=cream_output(r,0,k,y,wr);}
   }else if((l->fxKind[0][k]==13&&a->p[10]>1.5f&&r->fxKind[0][k]==13&&b->p[10]>1.5f)||(l->fxKind[0][k]==15&&a->p[11]>0&&r->fxKind[0][k]==15&&b->p[11]>0)){
    a->reverb.crossInput=(y-x)*.15f;b->reverb.crossInput=(x-y)*.15f;
    x=effectProcess(l,0,k,x);y=effectProcess(r,0,k,y);
    a->reverb.crossInput=b->reverb.crossInput=0;
   }else if(l->fxKind[0][k]==3&&a->p[24]>0){
    int lp=l->delayPosition[0][k],rp=r->delayPosition[0][k];
    float dl=tap_capacity(l->delay[0][k],lp,a->p[25]*l->rate,l->delayLength),dr=tap_capacity(r->delay[0][k],rp,a->p[26]*r->rate,r->delayLength);
    if(a->p[28]>20){a->z[2]+=a->coef[4]*(dl-a->z[2]);dl-=a->z[2];}
    if(b->p[28]>20){b->z[2]+=b->coef[4]*(dr-b->z[2]);dr-=b->z[2];}
    if(a->p[29]<20000){a->z[3]+=a->coef[5]*(dl-a->z[3]);dl=a->z[3];}
    if(b->p[29]<20000){b->z[3]+=b->coef[5]*(dr-b->z[3]);dr=b->z[3];}
    float feedback=a->p[0],mix=a->p[3],dryLeft=x,dryRight=y;
    float il=a->p[27]>0?(x+y)*.5f:x,ir=a->p[27]>0?0:y;
    if(a->p[30]>0 && b->p[30]>0){
     int li=(int)a->p[7],ri=(int)b->p[7];
     float lin=li==0?0:li==1?x:li==2?y:li==3?(x+y)*.5f:(x-y)*.5f;
     float rin=ri==0?0:ri==1?x:ri==2?y:ri==3?(x+y)*.5f:(x-y)*.5f;
     l->delay[0][k][lp]=fminf(16,fmaxf(-16,lin+dl*a->p[4]+dr*a->p[5]));
     r->delay[0][k][rp]=fminf(16,fmaxf(-16,rin+dr*b->p[4]+dl*b->p[5]));
     x=x*(1-a->p[6])+dl*a->p[6];y=y*(1-b->p[6])+dr*b->p[6];
    }else{
     l->delay[0][k][lp]=fminf(16,fmaxf(-16,il+(a->p[27]>0?dr:dl)*feedback));
     r->delay[0][k][rp]=fminf(16,fmaxf(-16,ir+(a->p[27]>0?dl:dr)*feedback));
     x=x*(1-mix)+dl*mix;y=y*(1-mix)+dr*mix;
    }
    if(a->p[31]>0 && b->p[31]>0){for(int i=0;i<2;i++){a->delayLevels[i]+=a->coef[6]*(a->p[8+i]-a->delayLevels[i]);b->delayLevels[i]+=b->coef[6]*(b->p[8+i]-b->delayLevels[i]);}x=dryLeft*a->delayLevels[0]+dl*a->delayLevels[1];y=dryRight*b->delayLevels[0]+dr*b->delayLevels[1];}
    l->delayPosition[0][k]=next_delay_position(lp,l->delayLength);
    r->delayPosition[0][k]=next_delay_position(rp,r->delayLength);
   }else{
    if(l->fxKind[0][k])x=effectProcess(l,0,k,x);
    if(r->fxKind[0][k])y=effectProcess(r,0,k,y);
   }
  }
  left[n]=isfinite(x)?fminf(16,fmaxf(-16,x)):0;right[n]=isfinite(y)?fminf(16,fmaxf(-16,y)):0;
 }
}
void sk_render(SKSynth *s,float *left,float *right,uint32_t frames){
 commands(s);
 for(uint32_t n=0;n<frames;n++){
  float bus[BUSES]={0};float sumL=0,sumR=0;
  for(int l=0;l<BUSES;l++)if(s->remaining[l]){s->gain[l]+=s->delta[l];if(!--s->remaining[l])s->gain[l]=s->target[l];}
  for(int i=0;i<VOICES;i++){
   Voice *v=&s->voices[i];if(!v->active)continue;
   if(s->customEnvelope[v->layer]){float *e=s->adsr[v->layer];
    if(v->releasing)v->env*=exp(-9.210340372/(s->rate*e[3]));
    else if(v->age<e[0])v->env=fminf(1,v->env+1/(s->rate*e[0]));
    else v->env=fmaxf(e[2],v->env-(1-e[2])/(s->rate*e[1]));
   }else{
   double attack=v->instrument==1?0.35:0.006;
   if(v->releasing)v->env*=exp(-1.0/(s->rate*(v->instrument==1?1.2:0.3)));
   else v->env=fminf(1,v->env+1.0/(s->rate*attack));
   }
   if(v->releasing&&v->env<0.0001){v->active=0;continue;}
   double p=v->phase;float sample;
   if(v->instrument==0)sample=(sin(p)+0.35*sin(2*p)*exp(-v->age*1.7)+0.13*sin(3*p)*exp(-v->age*3))*exp(-v->age*0.45);
   else if(v->instrument==1)sample=0.6*sin(p)+0.25*sin(v->phase2)+0.15*sin(p*2);
   else sample=(sin(p)+0.45*sin(p*3)+0.2*sin(p*7))*exp(-v->age*1.5);
   bus[v->layer]+=sample*v->env*v->velocity*0.14;
   v->phase=fmod(p+v->step,TAU);v->phase2=fmod(v->phase2+v->step*1.003,TAU);v->age+=1/s->rate;
  }
  // Soft output limiting; bounded for large chords and sustained layers.
  for(int l=0;l<BUSES;l++){
   // Documented native order: source gain -> compressor -> Mod Filter ->
   // 8-band EQ -> three audio-effect slots -> pan -> performance fader. The
   // compressor therefore detects the source level, not an EQ boost or a
   // Mod-Filtered signal.
   float x=bus[l]*s->preGain[l];
   if(s->compressEnabled[l]){
    // Input gain and makeup belong to the compressed path, so the dry/wet mix
    // keeps a true bypass at 0%: neither gain may lift the unprocessed signal.
    float dry=x,wet=x*s->compressorInput[l];float level=fabsf(wet),c=level>s->detector[l]?s->compAttack[l]:s->compRelease[l];s->detector[l]=c*s->detector[l]+(1-c)*level;float db=20*log10f(fmaxf(1e-9,s->detector[l]));float reduction=fmaxf(0,db-s->threshold[l])*(1-1/s->ratio[l]);wet*=powf(10,-reduction/20)*powf(10,s->makeup[l]/20);x=dry+(wet-dry)*s->compressorWet[l];
   }
   if(s->cutoff[l]<20000)x=process(&s->filter[l],x);
   for(int band=0;band<8;band++)x=process(&s->eq[l][band],x);

   float spread=0;
   for(int k=0;k<3;k++)if(s->fxKind[l][k]){x=effectProcess(s,l,k,x);spread+=s->effect[l][k].stereo;}
   // Pan is the last stereo stage; the performance fader scales both sides.
   float pan=s->pan[l];
   float panL=(pan>0?1-pan:1)*(1-fminf(1,fmaxf(0,spread)));
   float panR=(pan<0?1+pan:1)*(1-fminf(1,fmaxf(0,-spread)));
   x*=s->gain[l];
   sumL+=x*panL;sumR+=x*panR;
  }
  left[n]=tanhf(sumL);if(right)right[n]=tanhf(sumR);
 }
}
// Decode each packet synchronously with its own driver stamp. Retain the
// untimed entrypoint for existing C consumers without changing their ABI.
void sk_read_midi_timed(const MIDIEventList *list,SKMIDITimedEvent callback,void *context){
 if(!list||!callback)return;
 const MIDIEventPacket *p=&list->packet[0];
 for(uint32_t i=0;i<list->numPackets;i++,p=MIDIEventPacketNext(p)){
  for(uint32_t j=0;j<p->wordCount;){uint32_t w=p->words[j];unsigned type=w>>28;
   unsigned size=(type<=2||type==6||type==7)?1:(type==3||type==4||type==8||type==9||type==10)?2:4;
   if(j+size>p->wordCount)break;
   uint8_t status=(w>>16)&255,d1=(w>>8)&127,d2=w&127;
   if(type==2)callback(context,status,d1,d2,p->timeStamp);
   else if(type==1&&status>=0xF8)callback(context,status,0,0,p->timeStamp);
   else if(type==4){unsigned kind=status&0xf0;uint32_t data=p->words[j+1];if(kind==0x90||kind==0x80)d2=(data>>25)&127;else if(kind==0xb0)d2=data>>25;else if(kind==0xc0){d1=(data>>24)&127;d2=0;}if(kind==0x90||kind==0x80||kind==0xb0||kind==0xc0)callback(context,status,d1,d2,p->timeStamp);}
   j+=size;
  }
 }
}
typedef struct { SKMIDIEvent callback; void *context; } SKLegacyMIDIContext;
static void sk_legacy_midi_event(void *opaque,uint8_t status,uint8_t a,uint8_t b,uint64_t ticks){
 (void)ticks;SKLegacyMIDIContext *legacy=opaque;legacy->callback(legacy->context,status,a,b);
}
void sk_read_midi(const MIDIEventList *list,SKMIDIEvent callback,void *context){
 if(!callback)return;SKLegacyMIDIContext legacy={callback,context};
 sk_read_midi_timed(list,sk_legacy_midi_event,&legacy);
}
// Independent metronome. It has no signal path through the synth above, so the
// host can mix it after the shared reverb and set its level predictably.
#define METRONOME_QUEUE 64
// Clock ticks yield this many slots so Start/Continue/Stop can still be queued
// while the render thread is stopped or delayed.
#define METRONOME_TRANSPORT_RESERVE 4
#define METRONOME_PEAK 0.2f
typedef struct { int kind; SKMetronomeSettings settings; float value; int flag; double when; } MetronomeCommand;
struct SKMetronome {
 double rate;
 SKMetronomeSettings settings;
 double tempo,interval,remaining;
 unsigned beat,step,noise;
 double phase;
 float envelope,decay,woodDecay,master;
 int followsMaster,enabled,requestedEnabled;
 int externalClock,clockHasLast;
 unsigned clockPulses;
 double clockLast,clockTick;
 int countInRemaining,countInOnly,countInStopPending;
 MetronomeCommand queue[METRONOME_QUEUE];
 _Atomic unsigned read,write;
};
static float metro_unit(float x){return isfinite(x)?fminf(1,fmaxf(0,x)):0;}
static double metro_interval(const SKMetronome*m){return m->rate*60.0/m->tempo/(double)m->settings.subdivision;}
// Drop rather than block: every setting is idempotent and the next control
// change republishes the full state. `reserve` keeps room for transport events
// when the queue is carrying a burst of clock ticks.
static int metro_push_reserved(SKMetronome*m,MetronomeCommand c,unsigned reserve){
 unsigned w=atomic_load_explicit(&m->write,memory_order_relaxed),next=(w+1)%METRONOME_QUEUE;
 unsigned read=atomic_load_explicit(&m->read,memory_order_acquire);
 unsigned free=(read+METRONOME_QUEUE-w-1)%METRONOME_QUEUE;
 if(free<=reserve)return 0;
 m->queue[w]=c;atomic_store_explicit(&m->write,next,memory_order_release);
 return 1;
}
static void metro_push(SKMetronome*m,MetronomeCommand c){(void)metro_push_reserved(m,c,0);}
SKMetronome *sk_metronome_create(double rate){
 if(!(rate>0))return NULL;
 SKMetronome*m=calloc(1,sizeof(*m));if(!m)return NULL;
 m->rate=rate;m->tempo=120;m->interval=rate/2;m->master=1;m->followsMaster=1;
 m->settings=(SKMetronomeSettings){.level=0.6f,.preset=0,.beatVelocity=0.7f,.downbeatEnabled=1,.downbeatVelocity=1,.beatsPerBar=4,.accentEvery=0,.subdivision=1};
 m->decay=(float)exp(-1.0/(rate*0.012));m->woodDecay=(float)exp(-1.0/(rate*0.006));
 atomic_init(&m->read,0);atomic_init(&m->write,0);
 return m;
}
void sk_metronome_destroy(SKMetronome*m){free(m);}
void sk_metronome_settings(SKMetronome*m,SKMetronomeSettings s){
 if(!m)return;
 s.level=metro_unit(s.level);s.beatVelocity=metro_unit(s.beatVelocity);s.downbeatVelocity=metro_unit(s.downbeatVelocity);
 s.preset=s.preset==1?1:0;
 s.beatsPerBar=s.beatsPerBar<1?1:s.beatsPerBar>16?16:s.beatsPerBar;
 s.accentEvery=s.accentEvery<0?0:s.accentEvery>16?16:s.accentEvery;
 s.subdivision=s.subdivision<1?1:s.subdivision>4?4:s.subdivision;
 metro_push(m,(MetronomeCommand){.kind=1,.settings=s});
}
void sk_metronome_enable(SKMetronome*m,int enabled){if(m)metro_push(m,(MetronomeCommand){.kind=2,.flag=enabled?1:0});}
void sk_metronome_tempo(SKMetronome*m,float tempo){if(m)metro_push(m,(MetronomeCommand){.kind=3,.value=isfinite(tempo)?fminf(300,fmaxf(20,tempo)):120});}
void sk_metronome_master(SKMetronome*m,float volume,int followsMaster){if(m)metro_push(m,(MetronomeCommand){.kind=4,.value=metro_unit(volume),.flag=followsMaster?1:0});}
void sk_metronome_count_in(SKMetronome*m,int bars){if(m)metro_push(m,(MetronomeCommand){.kind=6,.flag=bars<1?1:bars>16?16:bars});}
void sk_metronome_clock_enabled(SKMetronome*m,int enabled){if(m)metro_push(m,(MetronomeCommand){.kind=7,.flag=enabled?1:0});}
void sk_metronome_clock_event(SKMetronome*m,int event,double time){
 if(!m)return;
 int kind=event<0?0:event>3?3:event;
 MetronomeCommand c={.kind=8,.flag=kind,.when=time};
 if(kind==0)(void)metro_push_reserved(m,c,METRONOME_TRANSPORT_RESERVE);
 else metro_push(m,c);
}
void sk_metronome_reset(SKMetronome*m){if(m)metro_push(m,(MetronomeCommand){.kind=5});}
// Tempo and subdivision edits scale the pending interval instead of restarting
// it, so a change cannot double-trigger or skip the beat the performer hears.
static void metro_rescale(SKMetronome*m,double old){
 if(m->enabled&&m->remaining>0&&old>0)m->remaining=m->remaining*(m->interval/old);
 if(m->remaining>m->interval)m->remaining=m->interval;
}
static void metro_apply(SKMetronome*m,const MetronomeCommand*c){
 double old=m->interval;
 if(c->kind==1){
  m->settings=c->settings;m->interval=metro_interval(m);metro_rescale(m,old);
  if(m->step>=(unsigned)m->settings.subdivision)m->step=0;
  if(m->beat>=(unsigned)m->settings.beatsPerBar)m->beat=0;
 }else if(c->kind==2){
  int wasRequested=m->requestedEnabled;
  m->requestedEnabled=c->flag;
  if(c->flag){
   // Promoting a temporary count-in must preserve the running phase.
   m->countInRemaining=0;m->countInOnly=0;m->countInStopPending=0;
   if(!m->externalClock&&!m->enabled){m->enabled=1;m->beat=0;m->step=0;m->remaining=0;m->envelope=0;m->phase=0;}
  }else if(wasRequested || !m->countInOnly){m->enabled=0;m->envelope=0;m->countInRemaining=0;m->countInOnly=0;m->countInStopPending=0;}
 }else if(c->kind==3){m->tempo=c->value;m->interval=metro_interval(m);metro_rescale(m,old);}
 else if(c->kind==4){m->master=c->value;m->followsMaster=c->flag;}
 else if(c->kind==5){if(m->countInOnly)m->enabled=m->requestedEnabled;m->beat=0;m->step=0;m->remaining=m->interval;m->envelope=0;m->phase=0;m->countInRemaining=0;m->countInOnly=0;m->countInStopPending=0;}
 else if(c->kind==6){
  int wasEnabled=m->enabled;
  m->countInOnly=!m->requestedEnabled;
  m->countInStopPending=0;
  if(m->countInOnly){
   // A temporary count-in starts or restarts on a downbeat. Repeated requests
   // stay temporary even though `enabled` is already true from the first one.
   m->countInRemaining=c->flag*m->settings.beatsPerBar*m->settings.subdivision;
   m->enabled=1;m->beat=0;m->step=0;m->remaining=0;m->envelope=0;m->phase=0;
  }else{
   // The normal click is already wanted. Preserve its scheduler phase instead
   // of inserting an early downbeat; Count In has no audible effect here.
   m->countInRemaining=0;
   if(!wasEnabled){m->enabled=1;m->beat=0;m->step=0;m->remaining=0;m->envelope=0;m->phase=0;}
  }
 }else if(c->kind==7){
  if(m->externalClock!=c->flag){
   m->externalClock=c->flag;
   m->clockPulses=0;m->clockHasLast=0;m->clockTick=0;
   // Count-in belongs to the internal clock. A mode change cancels it instead
   // of leaving a temporary stop pending for a later normal click.
   m->countInRemaining=0;m->countInOnly=0;m->countInStopPending=0;
   if(m->externalClock){m->enabled=0;m->envelope=0;}
   else{m->enabled=m->requestedEnabled;}
  }
 }else if(c->kind==8&&m->externalClock&&m->requestedEnabled){
  if(c->flag==1){
   m->enabled=1;m->beat=0;m->step=0;m->remaining=0;m->envelope=0;m->phase=0;
   m->clockPulses=0;m->clockTick=0;m->clockLast=c->when;m->clockHasLast=isfinite(c->when);
   m->countInRemaining=0;m->countInOnly=0;m->countInStopPending=0;
  }else if(c->flag==2){
   m->enabled=1;m->remaining=0;m->envelope=0;m->phase=0;
   m->clockPulses=0;m->clockTick=0;m->clockLast=c->when;m->clockHasLast=isfinite(c->when);
   m->countInRemaining=0;m->countInOnly=0;m->countInStopPending=0;
  }else if(c->flag==3){
   m->enabled=0;m->envelope=0;m->clockHasLast=0;m->clockPulses=0;
   m->countInRemaining=0;m->countInOnly=0;m->countInStopPending=0;
  }else if(c->flag==0&&m->enabled&&isfinite(c->when)){
   if(m->clockHasLast){
    double delta=c->when-m->clockLast;
    if(delta>0.001&&delta<1){
     if(m->clockTick<=0)m->clockTick=delta;
     else m->clockTick+=(delta-m->clockTick)*0.125;
    }
   }
   m->clockLast=c->when;m->clockHasLast=1;
   m->clockPulses++;
   if(m->clockPulses%24==0&&m->clockTick>0){
    double tempo=fmin(300,fmax(20,60.0/(m->clockTick*24.0)));
    m->tempo=tempo;m->interval=metro_interval(m);metro_rescale(m,old);
   }
  }
 }
}
static void metro_trigger(SKMetronome*m){
 const SKMetronomeSettings*s=&m->settings;float amp=METRONOME_PEAK*s->level;
 if(m->step>0)amp*=s->beatVelocity*0.55f;
 else if(m->beat==0&&s->downbeatEnabled)amp*=s->downbeatVelocity;
 else if(m->beat>0&&s->accentEvery>0&&m->beat%(unsigned)s->accentEvery==0)amp*=fminf(1,s->beatVelocity*1.25f);
 else amp*=s->beatVelocity;
 m->envelope=amp;m->phase=0;
 m->noise=0x9e3779b9u+(m->beat+1)*2654435761u+(m->step+1)*40503u;
 m->step++;if(m->step>=(unsigned)s->subdivision){m->step=0;m->beat=(m->beat+1)%(unsigned)s->beatsPerBar;}
 if(m->countInRemaining>0){m->countInRemaining--;if(m->countInRemaining==0&&m->countInOnly)m->countInStopPending=1;}
}
// Two independent synthesized timbres; extend with another preset branch and a
// matching catalog entry. No recorded or vendor click samples are used.
static float metro_sample(SKMetronome*m){
 if(m->envelope<1e-5f)return 0;
 float env=m->envelope,y;
 if(m->settings.preset==1){
  unsigned x=m->noise;x^=x<<13;x^=x>>17;x^=x<<5;m->noise=x;
  float noise=(float)(x>>9)/4194304.0f-1;
  y=(0.6f*sinf((float)m->phase)+0.25f*sinf((float)m->phase*2.37f)+0.15f*noise)*env;
  m->phase+=TAU*920.0/m->rate;m->envelope*=m->woodDecay;
 }else{y=sinf((float)m->phase)*env;m->phase+=TAU*1760.0/m->rate;m->envelope*=m->decay;}
 if(m->phase>TAU)m->phase-=TAU;
 return y;
}
void sk_metronome_render(SKMetronome*m,float*left,float*right,uint32_t frames){
 if(!m)return;
 for(;;){
  unsigned rd=atomic_load_explicit(&m->read,memory_order_relaxed);
  if(rd==atomic_load_explicit(&m->write,memory_order_acquire))break;
  MetronomeCommand c=m->queue[rd];atomic_store_explicit(&m->read,(rd+1)%METRONOME_QUEUE,memory_order_release);
  metro_apply(m,&c);
 }
 float gain=m->followsMaster?m->master:1;
 for(uint32_t n=0;n<frames;n++){
  float y=0;
  if(m->enabled){
   while(m->remaining<=0){if(!m->countInStopPending)metro_trigger(m);m->remaining+=m->interval;}
   m->remaining-=1;y=metro_sample(m)*gain;
   if(m->countInStopPending&&m->envelope<1e-5f){m->enabled=0;m->countInStopPending=0;m->countInOnly=0;y=0;}
  }else{m->envelope=0;m->phase=0;}
  if(!isfinite(y))y=0;if(fabsf(y)>1)y=y>0?1:-1;
  if(left)left[n]=y;if(right)right[n]=y;
 }
}
