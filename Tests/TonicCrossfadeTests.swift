import Foundation
@main struct TonicCrossfadeTests {
 static func main() throws {
  let store=PerformanceStore();store.setlist=TestFixtures.setlist()
  try store.audio.prepareOffline();store.start();for i in store.patch.layers.indices {store.setGain(i,0)}
  store.master=0.3;store.reverb=0;store.tonicCrossover=0.5
  store.setTonicInstrument(TestFixtures.padSound());store.toggleTonic(0)
  let rack=store.audio.externalRack!
  func render(_ count:Int)throws->Double {var sum=0.0;for _ in 0..<count {let b=try store.audio.offlineBlock();for c in 0..<2 {for i in 0..<Int(b.frameLength) {let v=b.floatChannelData![c][i];assert(v.isFinite);sum+=Double(v*v)}}};return sum}
  let first=try render(100);assert(first>0.001);assert(rack.debugTonicLevels==[1,0])
  assert(rack.debugTonicPitches == [36, 43, 48])
  store.tonicVoicing = .major
  _ = try render(100)
  assert(rack.debugTonicPitches == [36, 43, 48, 52])
  store.tonicVoicing = .minor
  _ = try render(100)
  assert(rack.debugTonicPitches == [36, 43, 48, 51])
  store.tonicVoicing = .open
  _ = try render(100)
  let generation=rack.graphGeneration
  store.selectTonicRoot(7);_ = try render(15)
  let middle=rack.debugTonicLevels;assert(middle[0]>0 && middle[1]>0 && abs(middle.reduce(0){$0+$1*$1}-1)<0.001)
  store.tonicBrightness=0.2;store.tonicShimmer=0.7
  assert(rack.debugTonicLevels==middle,"Effect controls must not reset the bank fade")
  store.selectTonicRoot(2);store.selectTonicRoot(5)
  _ = try render(120);assert(rack.debugTonicRoot==5 && rack.debugTonicLevels.sorted()==[0,1],"Rapid retarget must keep only the latest queued root")
  assert(rack.graphGeneration==generation,"Root/control changes must not rebuild the graph")
  store.selectTonicRoot(8);_ = try render(10);store.toggleTonic(8);_ = try render(100)
  assert(rack.debugTonicLevels==[0,0] && rack.debugTonicRoot==nil,"Power off must cancel queued and active transitions")
  store.toggleTonic(3);_ = try render(30);store.panic();assert(rack.debugTonicLevels==[0,0] && rack.debugTonicRoot==nil)
  _ = try render(100);assert(rack.debugTonicRoot==nil)
  store.toggleTonic(9);let resumed=try render(100);assert(resumed>0.001)
  let settings=SessionSettings(tonicCrossover:4);assert(settings.validate());let restored=try JSONDecoder().decode(SessionSettings.self,from:JSONEncoder().encode(settings));assert(restored.tonicCrossover==4)
  assert(!SessionSettings(tonicCrossover:.nan).validate());assert(!SessionSettings(tonicCrossover:21).validate())
  store.panic();store.tonicCrossover=0.05;store.tonicShimmer=0;store.tonicBrightness=1;store.toggleTonic(11)
  _ = try render(100);let bright=try render(100)
  store.tonicBrightness=0;_ = try render(100);let dark=try render(100)
  assert(bright>dark*1.1,"Brightness must measurably filter rendered pad audio: \(bright) vs \(dark)")
  store.tonicBrightness=1;store.tonicShimmer=1;_ = try render(300);let shimmer=try render(100)
  assert(abs(shimmer-bright)>bright*0.01,"Shimmer must change rendered output, not only its label")
  store.panic();print("Measured brightness energy \(bright) → \(dark), shimmer \(shimmer)")
  print("PASS tonic crossfade: two banks, overlap, latest queued root, no graph churn, effect edits preserve fades, power/Panic cancellation, fresh playback and settings bounds")
 }
}
