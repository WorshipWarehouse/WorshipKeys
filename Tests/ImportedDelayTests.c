#include "Synth.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
static void configure(SKSynth*s,float left,float right,int ping){
 sk_effect(s,0,0,3,1);sk_effect_parameter(s,0,0,0,.5f);sk_effect_parameter(s,0,0,1,1);sk_effect_parameter(s,0,0,2,20000);sk_effect_parameter(s,0,0,3,1);
 sk_imported_delay(s,0,1,left,right,ping,20,20000);
}
static void fractional_wrap(void){
 enum { rate=48000, capacity=rate*2, block=128, impulse=capacity-1 };
 SKSynth *left=sk_create_effects(rate),*right=sk_create_effects(rate);
 assert(left&&right);
 // The binary-exact 1/512 s offset is 93.75 samples. The second echo
 // sample interpolates across the last and first cells of the ring.
 configure(left,1.0f/512,1.0f/512,0);
 configure(right,1.0f/512,1.0f/512,0);
 sk_effect_parameter(left,0,0,0,0);
 sk_effect_parameter(right,0,0,0,0);
 for(int start=0;start<capacity+block;start+=block){
  float l[block],r[block];
  for(int i=0;i<block;i++){l[i]=start+i==impulse?1:0;r[i]=0;}
  sk_process_effects_stereo(left,right,l,r,block);
  for(int i=0;i<block;i++){
   int frame=start+i;
   float expected=frame==impulse+93?.25f:frame==impulse+94?.75f:0;
   assert(l[i]==expected&&r[i]==0);
  }
 }
 sk_destroy(left);
 sk_destroy(right);
}
static void panic_clears_shared_history(void){
 enum { rate=48000, frames=8192 };
 SKSynth *left=sk_create_effects(rate),*right=sk_create_effects(rate);
 assert(left&&right);
 // The left slot drives the stereo processor even with the right slot off.
 // A reset on the right should delete only the queued right echo.
 configure(left,.125f,.125f,0);
 sk_imported_delay(right,0,0,.125f,.125f,0,20,20000);
 for(int trial=0;trial<4;trial++){
  sk_panic(left);
  sk_panic(right);
  float l[frames],r[frames];
  // Put the impulse near the end so a reset to position zero encounters
  // stale data before the right history can overwrite it with silence.
  for(int remaining=2*rate-1024;remaining>0;){
   int count=remaining<frames?remaining:frames;
   memset(l,0,sizeof(l));memset(r,0,sizeof(r));
   sk_process_effects_stereo(left,right,l,r,count);
   remaining-=count;
  }
  memset(l,0,sizeof(l));memset(r,0,sizeof(r));
  l[0]=r[0]=1;
  sk_process_effects_stereo(left,right,l,r,128);
  if(trial==1)sk_panic(right);
  if(trial==2)sk_panic_channel(right,0);
  if(trial==3)for(int i=0;i<4096;i++)sk_clock(right,120); // Force queue overflow recovery.
  sk_process_effects_stereo(left,right,l+128,r+128,frames-128);
  assert(l[6000]==1);
  assert(r[6000]==(trial==0?1:0));
  if(trial!=0)for(int i=0;i<frames;i++)assert(r[i]==0);
 }
 sk_destroy(left);
 sk_destroy(right);
}
int main(void){
 fractional_wrap();
 panic_clears_shared_history();
 const int frames=200000;float*l=calloc(frames,sizeof(float)),*r=calloc(frames,sizeof(float));
 SKSynth*a=sk_create_effects_with_capacity(48000,16),*b=sk_create_effects_with_capacity(48000,16);assert(a&&b&&l&&r);
 configure(a,.1f,.2f,0);configure(b,.1f,.2f,0);l[0]=r[0]=1;sk_process_effects_stereo(a,b,l,r,20000);
 assert(fabsf(l[4800]-1)<.001f&&fabsf(r[9600]-1)<.001f);assert(fabsf(l[9600]-.5f)<.001f&&fabsf(r[4800])<.001f);
 sk_panic(a);sk_panic(b);configure(a,.1f,.2f,1);configure(b,.1f,.2f,1);
 for(int i=0;i<frames;i++)l[i]=r[i]=0;l[0]=r[0]=1;sk_process_effects_stereo(a,b,l,r,20000);
 assert(fabsf(l[4800]-1)<.001f&&fabsf(r[4800])<.001f);assert(fabsf(r[14400]-.5f)<.001f);
 sk_panic(a);sk_panic(b);configure(a,3,3,0);configure(b,3,3,0);
 for(int i=0;i<frames;i++)l[i]=r[i]=0;l[0]=1;sk_process_effects_stereo(a,b,l,r,frames);
 assert(fabsf(l[144000]-1)<.001f);for(int i=0;i<frames;i++){assert(isfinite(l[i])&&isfinite(r[i]));if(i<144000)assert(fabsf(l[i])<.001f);}
 sk_panic(a);sk_panic(b);for(int i=0;i<frames;i++)l[i]=r[i]=0;sk_process_effects_stereo(a,b,l,r,frames);for(int i=0;i<frames;i++)assert(l[i]==0&&r[i]==0);
 sk_panic(a);sk_panic(b);configure(a,.1f,.2f,0);configure(b,.1f,.2f,0);
 sk_imported_delay_channel(a,0,1,.2f,0,1,1);sk_imported_delay_channel(b,0,1,.3f,.4f,.5f,2);
 for(int i=0;i<frames;i++)l[i]=r[i]=0;l[0]=1;sk_process_effects_stereo(a,b,l,r,30000);
 assert(fabsf(l[4800]-1)<.001f);assert(fabsf(l[9600]-.2f)<.001f);
 assert(fabsf(r[14400]-.2f)<.001f); // left echo .4 cross * right .5 mix
 for(int i=0;i<30000;i++)assert(isfinite(l[i])&&isfinite(r[i]));
 sk_panic(a);sk_panic(b);configure(a,.1f,.2f,0);configure(b,.1f,.2f,0);
 sk_imported_delay_channel(a,0,1,-.5f,0,1,2);sk_imported_delay_channel(b,0,1,0,0,0,0);
 for(int i=0;i<frames;i++)l[i]=r[i]=0;r[0]=1;sk_process_effects_stereo(a,b,l,r,15000);
 assert(fabsf(l[4800]-1)<.001f && fabsf(l[9600]+.5f)<.001f && fabsf(r[0]-1)<.001f);
 sk_destroy(a);sk_destroy(b);free(l);free(r);puts("PASS: independent stereo delay times, linear feedback, ping-pong cross-feedback, three-second delay and panic silence");
}
