import WidgetKit
import SwiftUI
import AppIntents


// Other-certificate fix: discover App Group from the embedded
// provisioning profile (host app bundle; appex reads the same
// host profile). Prefer hardcoded owner group when entitled,
// else first entitled group.*, else fallback. (SecTask APIs are
// macOS-only in the SDK.)
func resolvedGroupID(_ fallback:String)->String{
 let bundle=Bundle.main.bundleURL
 let candidates=[bundle.appendingPathComponent("embedded.mobileprovision"),
                 bundle.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("embedded.mobileprovision")]
 for url in candidates{
  guard let raw=try? Data(contentsOf:url),
        let start=raw.range(of:Data("<?xml".utf8)),
        let end=raw.range(of:Data("</plist>".utf8),options:.backwards) else{ continue }
  let plist=raw.subdata(in:start.lowerBound..<end.upperBound)
  guard let root=try? PropertyListSerialization.propertyList(from:plist,options:[],format:nil) as? [String:Any],
        let ent=root["Entitlements"] as? [String:Any],
        let groups=ent["com.apple.security.application-groups"] as? [String],!groups.isEmpty else{ continue }
  if groups.contains(fallback){ return fallback }
  return groups.first(where:{$0.hasPrefix("group.")}) ?? fallback
 }
 return fallback
}
let groupID=resolvedGroupID("group.a4cb01159be1f588.1")
var lastProviderLog=""
func wlog(_ msg:String){ guard UserDefaults(suiteName:groupID)?.bool(forKey:"widgetLogEnabled")==true else{return}; if let dir=FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:groupID){ let line="\(Date().timeIntervalSince1970) widget \(msg)\n"; let u=dir.appendingPathComponent("bridge-log.txt"); if let h=try? FileHandle(forWritingTo:u){ h.seekToEndOfFile(); h.write(line.data(using:.utf8)!); try? h.close() } else { try? line.write(to:u,atomically:true,encoding:.utf8) } } }

// Continuous rotation: WidgetKit._ClockHandRotationEffect (public in
// iOS 14-15.6 SDK, removed from interface at 16.1, symbol still exported;
// render server rotates continuously, no timeline frames). Runtime bridge
// adapted from giljihun/ClockHandKit (MIT): _typeByName + Codable payload.
// honorIdealizedDate required by iOS 27 decoder, ignored earlier.
struct ClockHandData:Encodable{
 let period:Double;let timeZone:TimeZone;let anchor:UnitPoint
 enum CodingKeys:String,CodingKey{case period,timeZone,anchor,honorIdealizedDate}
 func encode(to encoder:Encoder)throws{
  var c=encoder.container(keyedBy:CodingKeys.self)
  try c.encode(period,forKey:.period)
  try c.encode(timeZone,forKey:.timeZone)
  try c.encode(false,forKey:.honorIdealizedDate)
  var a=c.nestedUnkeyedContainer(forKey:.anchor)
  try a.encode(Double(anchor.x));try a.encode(Double(anchor.y))
 }
}
func applyClockHand<V:View>(_ view:V,period:Double)->AnyView{
 guard let t=_typeByName("9WidgetKit24_ClockHandRotationEffectV"),
       let dt=t as? any Decodable.Type,
       let json=try? JSONEncoder().encode(ClockHandData(period:period,timeZone:.current,anchor:.center)),
       let decoded=try? JSONDecoder().decode(dt,from:json),
       let modifier=decoded as? any ViewModifier
 else{ wlog("clockhand bridge FAIL period=\(period)"); return AnyView(view) }
 return AnyView(applyMod(view,modifier:modifier))
}
func applyMod<V:View,M:ViewModifier>(_ view:V,modifier:M)->some View{view.modifier(modifier)}
extension View{
 func clockHandSpin(period:Double)->some View{applyClockHand(self,period:period)}
}
struct TogglePlayIntent:AudioPlaybackIntent{
 static var title:LocalizedStringResource="播放/暂停"
 static var isDiscoverable=false
 // bridge25: state-separated tap. This intent is only bound while
 // PLAYING (app alive with audio session, bridge polling), so pause
 // is instant. bridge24 device log proved BOTH conditional-open
 // routes dead in widget intent context: continueInForeground
 // foreground-FAIL LNActionExecutorErrorDomain Code=2018 (canContinue
 // =true, system refused, 6 attempts) and URL scheme appFound=false.
 // Paused tap therefore uses PlayOpenIntent below (openAppWhenRun,
 // the system-sanctioned host-app open) instead of retrying those.
 func perform()async throws->some IntentResult{
  let t0=Date().timeIntervalSince1970
  func el()->String{String(format:"%.3f",Date().timeIntervalSince1970-t0)}
  let dir=FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:groupID)
  var hbAge = -1.0; var hbState="none"
  if let dir=dir,let t=try? String(contentsOf:dir.appendingPathComponent("heartbeat.txt"),encoding:.utf8){
   let parts=t.split(separator:" "); if parts.count>=2{ hbAge=t0-(Double(parts[0]) ?? t0); hbState=String(parts[1]) }
  }
  let d=UserDefaults(suiteName:groupID)
  let cur=d?.bool(forKey:"playing") ?? false
  let desired = !cur
  let stamp=t0
  wlog("intent begin cur=\(cur) desired=\(desired) stamp=\(stamp) heartbeatAge=\(String(format:"%.2f",hbAge)) heartbeatState=\(hbState) title=\(d?.string(forKey:"title") ?? "")")
  // bridge26 hybrid: paused + stale heartbeat = app suspended, a
  // command would无人执行 and intent cannot open the app (dead
  // routes bridge24/25). Switch widget to Link form; next tap opens
  // Coda and auto-plays via URL callback. Fresh heartbeat falls
  // through to direct toggle play, no app open.
  if desired && hbAge>3{
   d?.set(true,forKey:"tapLink"); d?.synchronize()
   WidgetCenter.shared.reloadTimelines(ofKind:"CodaPlayerWidget")
   wlog("intent direct-play stale-heartbeat heartbeatAge=\(String(format:"%.2f",hbAge)) switch-to-link stamp=\(stamp) elapsed=\(el())")
   return .result()
  }
  if desired{ wlog("intent direct-play fresh-heartbeat heartbeatAge=\(String(format:"%.2f",hbAge)) stamp=\(stamp)") }
  d?.set(desired,forKey:"playing"); d?.set(desired,forKey:"desiredPlaying")
  d?.set(stamp,forKey:"commandStamp"); d?.set(stamp,forKey:"stamp")
  d?.synchronize()
  if let dir=dir{
   try? "\(stamp) \(desired ? 1 : 0)".write(to:dir.appendingPathComponent("command.txt"),atomically:true,encoding:.utf8)
  }
  wlog("intent cmd-written stamp=\(stamp) elapsed=\(el())")
  CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),CFNotificationName("coda.widget.toggle" as CFString),nil,nil,true)
  WidgetCenter.shared.reloadTimelines(ofKind:"CodaPlayerWidget")
  wlog("intent reload-sent stamp=\(stamp) elapsed=\(el())")
  // bridge23: optimistic form change first. bridge22 waited up to
  // 3.2s for result.txt inside perform(), and the widget form only
  // changed after perform() returned (device: tap got slow). Now
  // wait only a short ack window (0.7s): ack means bridge alive and
  // toggling; return at once so animation plays immediately. Final
  // verify runs async in the bridge; on MISMATCH it reverts the
  // form and tries opening Coda, logging every step. No ack in
  // 0.7s = app killed/unresponsive: try opening Coda here.
  let ackURL=dir?.appendingPathComponent("ack.txt")
  var acked=false
  for _ in 0..<14{
   if let u=ackURL,let t=try? String(contentsOf:u,encoding:.utf8),abs((Double(t) ?? 0)-stamp)<0.001{ acked=true; break }
   try? await Task.sleep(nanoseconds:50_000_000)
  }
  wlog("intent ack-wait acked=\(acked) stamp=\(stamp) elapsed=\(el())")
  if acked{
   d?.set(false,forKey:"tapLink"); d?.synchronize()
   wlog("intent return-fast stamp=\(stamp) elapsed=\(el())")
   return .result()
  }
  // No ack while playing form shown: app died under a stale playing
  // entry. Revert form to real (paused) state; next tap is then the
  // paused-state PlayOpenIntent, which opens Coda. No conditional
  // foreground attempt here: bridge24 log proved it refused.
  d?.set(false,forKey:"playing"); d?.set(false,forKey:"desiredPlaying")
  if desired{ d?.set(true,forKey:"tapLink") }
  d?.synchronize()
  WidgetCenter.shared.reloadTimelines(ofKind:"CodaPlayerWidget")
  wlog("intent form-reverted playing=false reason=no-ack desired=\(desired) switch-to-link=\(desired) stamp=\(stamp) elapsed=\(el())")
  wlog("intent return-noack stamp=\(stamp) elapsed=\(el())")
  return .result()
 }
}

// bridge26: paused-state tap is a system Link to coda-widget://open?play=1.
// bridge25 device log: openAppWhenRun intent produced NO intent log at
// all on paused tap (system never ran it), joining continueInForeground
// (Code=2018) and extension URL open (appFound=false) as dead routes.
// A widget Link is handled by the system itself: it foregrounds the
// app that registered the scheme, no extension code runs. The bridge
// hooks the host's openURL callbacks, sees play=1, writes the
// desired=play command and toggles; manual app open has no URL, so
// no误播. Scheme stays coda-widget (already registered in host
// Info.plist); if original-ID and changed-ID copies coexist, the
// system may open either registrant -- known tradeoff, logged.
struct Entry:TimelineEntry{let date:Date;let title:String;let artist:String;let album:String;let elapsed:Double;let duration:Double;let playing:Bool;let cover:UIImage?;var disc:UIImage?=nil;var tapLink:Bool=false;var bgMode:Int=0;var subtitle:String{album.isEmpty ? artist : (artist.isEmpty ? album : "\(artist) · \(album)")}}
struct Provider:TimelineProvider{
 func loadCover(_ name:String?)->UIImage?{
  guard let name=name,!name.isEmpty,
        let url=FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:groupID)?.appendingPathComponent(name),
        let data=try? Data(contentsOf:url),let raw=UIImage(data:data) else{ return nil }
  let maxPx:CGFloat=360; let px=max(raw.size.width,raw.size.height)*raw.scale
  if px>maxPx{ let sc=maxPx/px; let sz=CGSize(width:raw.size.width*sc,height:raw.size.height*sc)
   return UIGraphicsImageRenderer(size:sz).image{_ in raw.draw(in:CGRect(origin:.zero,size:sz))}
  }
  return raw
 }

 // v2.0 spin-smooth test: pre-render ONE circular disc bitmap with the
 // centre hole baked in, so the render server rotates a single flat
 // layer. Before, rotation composited the morph cover underneath +
 // circle-clipped cover + stroke overlay + centre-hole overlays, and
 // the owner saw steppy frame drops. 300px still > disc display size.
 func makeDisc(_ cover:UIImage?)->UIImage?{
  guard let cover=cover else{ return nil }
  let side:CGFloat=300
  let fmt=UIGraphicsImageRendererFormat(); fmt.scale=1; fmt.opaque=false
  return UIGraphicsImageRenderer(size:CGSize(width:side,height:side),format:fmt).image{ctx in
   let rect=CGRect(x:0,y:0,width:side,height:side)
   ctx.cgContext.addEllipse(in:rect); ctx.cgContext.clip()
   let iw=cover.size.width*cover.scale, ih=cover.size.height*cover.scale
   let sc=max(side/iw,side/ih)
   // spin2: bake ANGULAR MOTION BLUR into the disc bitmap. The system
   // clock-hand effect is render-server driven at ~20fps with no fps
   // parameter; at 12s/rev that is a 1.5-degree step per frame, which
   // reads as frame drops on a large disc (owner verdict on spin1:
   // still not smooth after bitmap/layer reduction). Drawing the
   // cover at 13 sub-angles spanning +-2.4 degrees with triangular
   // weights smears each step into the next, masking the stepping
   // while keeping the same 12s/rev speed and ONE rotating layer.
   // Disc is only visible while playing; morph cover stays sharp.
   let steps=13, span=2.4*Double.pi/180
   var wsum=0.0; for i in 0..<steps{ wsum += 1.0-abs(Double(i)-Double(steps-1)/2)/(Double(steps)/2) }
   for i in 0..<steps{
    let f=Double(i)/Double(steps-1)*2-1
    let wgt=(1.0-abs(f)*0.92)/wsum
    ctx.cgContext.saveGState()
    ctx.cgContext.translateBy(x:side/2,y:side/2)
    ctx.cgContext.rotate(by:CGFloat(f*span))
    ctx.cgContext.translateBy(x:-side/2,y:-side/2)
    cover.draw(in:CGRect(x:(side-iw*sc)/2,y:(side-ih*sc)/2,width:iw*sc,height:ih*sc),blendMode:.normal,alpha:CGFloat(min(1,wgt*3.2)))
    ctx.cgContext.restoreGState()
   }
   ctx.cgContext.setFillColor(UIColor.black.withAlphaComponent(0.35).cgColor)
   let hole=side*0.17
   ctx.cgContext.fillEllipse(in:CGRect(x:(side-hole)/2,y:(side-hole)/2,width:hole,height:hole))
   ctx.cgContext.setFillColor(UIColor.white.cgColor)
   let dot=side*0.06
   ctx.cgContext.fillEllipse(in:CGRect(x:(side-dot)/2,y:(side-dot)/2,width:dot,height:dot))
  }
 }
 // bridge18: predicted next track written by the bridge (next* keys).
 // Only trusted when it was predicted for the song now playing
 // (nextForTitle/nextForDuration match), so a stale prediction from a
 // previous song/session can never pre-schedule the wrong frame.
 func loadNext(_ date:Date,current:Entry)->Entry?{
  let d=UserDefaults(suiteName:groupID)
  guard let title=d?.string(forKey:"nextTitle"),!title.isEmpty else{ return nil }
  let forTitle=d?.string(forKey:"nextForTitle") ?? ""
  let forDur=d?.double(forKey:"nextForDuration") ?? 0
  if !forTitle.isEmpty && forTitle != current.title{ return nil }
  if forDur>0 && current.duration>0 && abs(forDur-current.duration)>2{ return nil }
  let nc=loadCover(d?.string(forKey:"nextCoverName"))
  return Entry(date:date,title:title,artist:d?.string(forKey:"nextArtist") ?? "",
               album:d?.string(forKey:"nextAlbum") ?? "",elapsed:0,
               duration:d?.double(forKey:"nextDuration") ?? 0,playing:true,
               cover:nc,disc:makeDisc(nc),tapLink:false,bgMode:current.bgMode)
 }
 func load(_ date:Date)->Entry{
  let d=UserDefaults(suiteName:groupID)
  let playing=d?.bool(forKey:"playing") ?? false
  let base=d?.double(forKey:"elapsed") ?? 0; let dur=d?.double(forKey:"duration") ?? 0
  let stamp=d?.double(forKey:"stamp") ?? date.timeIntervalSince1970
  var el=base+(playing ? max(0,date.timeIntervalSince1970-stamp):0); if dur>0{el=min(el,dur)}
  var img:UIImage?=nil
  if let name=d?.string(forKey:"coverName"),let url=FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:groupID)?.appendingPathComponent(name),let data=try? Data(contentsOf:url),let raw=UIImage(data:data){
   // Downsample before archiving: the clock-hand effect itself is smooth
   // (constant angular velocity, no fps parameter), but rotating a
   // full-resolution cover makes the render server resample a huge
   // bitmap every frame and it visibly stutters. 360px is >2x the small
   // widget disc, so paused full-cover stays sharp.
   let maxPx:CGFloat=360; let px=max(raw.size.width,raw.size.height)*raw.scale
   if px>maxPx{ let s=maxPx/px; let sz=CGSize(width:raw.size.width*s,height:raw.size.height*s)
    img=UIGraphicsImageRenderer(size:sz).image{_ in raw.draw(in:CGRect(origin:.zero,size:sz))}
   }else{ img=raw }
  }
  // bridge26 hybrid: paused tap direct-plays while the app is still
  // alive (fresh heartbeat), and only becomes a Link that opens Coda
  // once the app is suspended (stale heartbeat) or a direct attempt
  // got no ack (tapLink flag set by the intent).
  var hbAge=999.0
  if let dir=FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:groupID),
     let t=try? String(contentsOf:dir.appendingPathComponent("heartbeat.txt"),encoding:.utf8),
     let first=t.split(separator:" ").first,let hb=Double(first){ hbAge=date.timeIntervalSince1970-hb }
  let tapLink=(!playing) && (hbAge>3 || (d?.bool(forKey:"tapLink") ?? false))
  let plog="\(playing)|\(tapLink)|\(d?.string(forKey:"title") ?? "")|\(stamp)"; if plog != lastProviderLog{ lastProviderLog=plog; wlog("provider load tapMode=\(playing ? "pause-button" : (tapLink ? "paused-link-open" : "paused-direct-play")) heartbeatAge=\(String(format:"%.2f",hbAge)) playing=\(playing) title=\(d?.string(forKey:"title") ?? "") artist=\(d?.string(forKey:"artist") ?? "") album=\(d?.string(forKey:"album") ?? "") stampAge=\(date.timeIntervalSince1970-stamp) elapsed=\(el) dur=\(dur) endOffset=\(dur>0 ? date.timeIntervalSince1970-(stamp+(dur-base)) : -999) reloadDelay=\(date.timeIntervalSince1970-(d?.double(forKey:"reloadFireStamp") ?? 0)) policyDelay=\(date.timeIntervalSince1970-(d?.double(forKey:"nextPolicyStamp") ?? date.timeIntervalSince1970)) group=\(groupID) container=\(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:groupID) != nil) cover=\(img != nil) coverName=\(d?.string(forKey:"coverName") ?? "") ios=\(ProcessInfo.processInfo.operatingSystemVersionString)") }
  return Entry(date:date,title:d?.string(forKey:"title") ?? "暂无播放",artist:d?.string(forKey:"artist") ?? "Coda",album:d?.string(forKey:"album") ?? "",elapsed:el,duration:dur,playing:playing,cover:img,disc:makeDisc(img),tapLink:tapLink,bgMode:d?.integer(forKey:"widgetBackgroundMode") ?? 0)
 }
 func placeholder(in context:Context)->Entry{load(Date())}
 func getSnapshot(in context:Context,completion:@escaping(Entry)->Void){let e=load(Date()); wlog("provider snapshot playing=\(e.playing) title=\(e.title) elapsed=\(e.elapsed)"); completion(e)}
 func getTimeline(in context:Context,completion:@escaping(Timeline<Entry>)->Void){
  // bridge17: owner directed dropping the 1s renewal experiment
  // (bridge16 device verdict: 1s renewal had no effect). Back to long
  // policy: renew at song end +2s while playing, 3600s otherwise, so
  // no refresh budget is burned. Provider wake logging retained.
  // Also pre-schedule an end entry at song end (paused, elapsed=duration)
  // so if provider is not woken, widget stops at end instead of spinning
  // empty past the total time; timer text interval already caps there.
  let now=Date(); let e=load(now)
  let d=UserDefaults(suiteName:groupID)
  if e.playing && e.duration>0{
   let endIn=max(0,e.duration-e.elapsed)
   // bridge18: if the bridge predicted the next track, pre-schedule its
   // frame at this song's end (playing, elapsed 0, its own cover/timer)
   // so the widget switches by itself even if the provider is never
   // woken in the background. This only takes effect if the provider
   // was woken at least once before the song ends (home return / tap /
   // foreground refresh). Policy renews after the next song ends (+2s),
   // or at this song's end +2s when the next duration is unknown.
   if endIn>0,let next=loadNext(now.addingTimeInterval(endIn),current:e){
    let renewIn=endIn+(next.duration>0 ? next.duration+2 : 2)
    d?.set(now.timeIntervalSince1970+renewIn,forKey:"nextPolicyStamp"); d?.synchronize()
    wlog("provider timeline entries=2 playing=true title=\(e.title) elapsed=\(e.elapsed) policy=afterNextEnd renewIn=\(renewIn) endIn=\(endIn) nextTitle=\(next.title) nextDur=\(next.duration) nextCover=\(next.cover != nil) family=\(context.family)")
    completion(Timeline(entries:[e,next],policy:.after(now.addingTimeInterval(renewIn))))
    return
   }
   let renewIn=endIn+2
   d?.set(now.timeIntervalSince1970+renewIn,forKey:"nextPolicyStamp"); d?.synchronize()
   let endEntry=Entry(date:now.addingTimeInterval(endIn),title:e.title,artist:e.artist,album:e.album,elapsed:e.duration,duration:e.duration,playing:false,cover:e.cover,disc:e.disc,tapLink:false,bgMode:e.bgMode)
   wlog("provider timeline entries=2 playing=true title=\(e.title) elapsed=\(e.elapsed) policy=afterSongEnd renewIn=\(renewIn) endIn=\(endIn) endEntry=pausedAtEnd next=none family=\(context.family)")
   completion(Timeline(entries:[e,endEntry],policy:.after(now.addingTimeInterval(renewIn))))
  }else if e.playing{
   d?.set(now.timeIntervalSince1970+3600,forKey:"nextPolicyStamp"); d?.synchronize()
   wlog("provider timeline entries=1 playing=true title=\(e.title) elapsed=\(e.elapsed) policy=after3600 renewIn=3600 family=\(context.family)")
   completion(Timeline(entries:[e],policy:.after(now.addingTimeInterval(3600))))
  }else if !e.tapLink{
   // App may suspend seconds after pausing; pre-schedule the Link
   // form so a later tap opens Coda without needing a provider wake.
   var linkEntry=e; linkEntry.tapLink=true
   let linkDate=now.addingTimeInterval(8)
   linkEntry=Entry(date:linkDate,title:e.title,artist:e.artist,album:e.album,elapsed:e.elapsed,duration:e.duration,playing:false,cover:e.cover,disc:e.disc,tapLink:true,bgMode:e.bgMode)
   wlog("provider timeline entries=2 playing=false tapMode=paused-direct-play->paused-link-open in=8 title=\(e.title) elapsed=\(e.elapsed) policy=after3600 family=\(context.family)")
   completion(Timeline(entries:[e,linkEntry],policy:.after(now.addingTimeInterval(3600))))
  }else{
   wlog("provider timeline entries=1 playing=false tapMode=paused-link-open title=\(e.title) elapsed=\(e.elapsed) policy=after3600 family=\(context.family)")
   completion(Timeline(entries:[e],policy:.after(now.addingTimeInterval(3600))))
  }
 }
}
func fmt(_ s:Double)->String{let v=max(0,Int(s));return String(format:"%d:%02d",v/60,v%60)}
struct DigitText:View{var text:String
 var body:some View{HStack(spacing:0){ForEach(Array(text.enumerated()),id:\.offset){i,ch in Text(String(ch)).monospacedDigit().id("\(i)-\(ch)").transaction{tx in tx.animation=nil}.contentTransition(.identity)}}}}
struct TimeView:View{var entry:Entry;var size:CGFloat
 var body:some View{HStack(spacing:0){
  if entry.playing && entry.duration>0{
   // system-driven per-second progress, no timeline entries needed.
   // Timer text is greedy: unconstrained it stretches elapsed/total to
   // the widget edges (bridge13), and fixedSize made small blank and
   // medium lose the time row (bridge14, device-proven). Give it a
   // bounded frame sized to the digit count instead: finite proposal,
   // elapsed/total stay side by side as in bridge12.
   Text(timerInterval:entry.date.addingTimeInterval(-entry.elapsed)...entry.date.addingTimeInterval(entry.duration-entry.elapsed),countsDown:false,showsHours:false).monospacedDigit().lineLimit(1).frame(width:CGFloat(fmt(entry.duration).count)*size*0.62+2,alignment:.leading).clipped()
  }else{
   DigitText(text:fmt(entry.elapsed))
  }
  Text(" / ").monospacedDigit()
  DigitText(text:fmt(entry.duration))
 }.font(.system(size:size)).foregroundColor(.gray)}}
struct WidgetView:View{
 var entry:Entry
 @Environment(\.widgetFamily) var family
 @Environment(\.colorScheme) var scheme
 // v2.0 小组件背景: 0=跟随系统 1=深色模式(恒黑底白字) 2=浅色模式(恒白底黑字)
 var darkBG:Bool{ (entry.bgMode == 1) || ((entry.bgMode != 2) && (scheme == .dark)) }
 var bg:Color{darkBG ? .black : .white}
 var fg:Color{darkBG ? .white : .black}
 // bridge20: morph tuned frame-by-frame against the reference video.
 // Reference pause is ~0.6s, strongly decelerating: the SAME cover
 // image travels down from the disc position, scales 1.5x -> 1x and
 // its circular clip opens into the full square; text blurs out in
 // the first ~0.3s. Resume is the reverse, text fading in late.
 // bridge19 crossfaded two differently-scaled layers over 0.9s
 // easeInOut, which read as a ghostly dissolve. Here the paused
 // layer starts exactly at the disc's geometry (same scale, centre
 // and circular clip) and morphs as one image; the rotating disc
 // layer only fades in the first 0.18s so the upright cover takes
 // over without a visible double image. Separate animation specs
 // per property: morph 0.65s custom decelerating curve, disc fade
 // out 0.18s on pause but IN delayed 0.45s on resume (owner: the
 // resume-to-vinyl transition was the weak one; fading the rotating
 // disc in early showed its angle snapping against the upright
 // cover, so it now appears only once the morph has shrunk to disc
 // geometry and rotation picks up from there), text out 0.3s /
 // in 0.4s delayed 0.25s.
 var morph:Animation{.timingCurve(0.25,0.9,0.3,1.0,duration:0.65)}
 var body:some View{
  GeometryReader{g in
   let w=g.size.width,h=g.size.height
   let playing=entry.playing
   let medium=family == .systemMedium
   // Paused-layer geometry in the playing state = disc geometry.
   // Small: disc diameter 1.5w centred at y=-0.16w. Medium: disc
   // diameter 0.92h at left, centre x=14+0.46h. The full-cover
   // image (frame w x h, scaledToFill) is scaled/clipped/offset to
   // coincide with the disc, then morphs to scale 1, offset 0,
   // corner radius 0 (widget container clips the corners).
   let discScale:CGFloat=medium ? (h*0.92)/w : 1.5
   let discDX:CGFloat=medium ? (14+h*0.46)-w/2 : 0
   let discDY:CGFloat=medium ? 0 : -w*0.16-h/2
   ZStack{
    bg.frame(width:w,height:h)
    if let img=entry.cover{
     if medium{
      // bridge21 (owner device video, bridge20): medium morph layer
      // was the wide w x h image scaled by (0.92h)/w -- a wide pill
      // that never coincided with the left disc, so resume showed
      // pill + disc double ghost, an ellipse stretch (owner: "先变
      // 成椭圆了"), and paused could sit inset with a white border.
      // Medium now morphs ONE square image with uniform scale only
      // (never non-uniform frame stretch): playing = scaled to disc
      // diameter, circular clip, offset to disc centre, exactly
      // coinciding with the rotating disc; paused = scale 1, square
      // corners, width w+4 overscan, height overflow clipped by the
      // widget container, so the cover fills with no white border.
      // Clip is a true circle at every intermediate scale.
      Image(uiImage:img).resizable().scaledToFill()
       .frame(width:w+4,height:w+4)
       .clipShape(RoundedRectangle(cornerRadius:playing ? (w+4)/2 : 0,style:.continuous))
       .scaleEffect(playing ? (h*0.92)/(w+4) : 1.0)
       .offset(x:playing ? (14+h*0.46)-w/2 : 0,y:0)
       .animation(morph,value:playing)
       // spin-smooth: once morph lands, drop the under-layer so only
       // the single disc bitmap composites while rotating.
       .opacity(playing ? 0 : 1)
       .animation(playing ? .linear(duration:0.01).delay(0.7) : .linear(duration:0.01),value:playing)
     }else{
      Image(uiImage:img).resizable().scaledToFill().frame(width:w,height:h)
       .clipShape(RoundedRectangle(cornerRadius:playing ? min(w,h)/2 : 0,style:.continuous))
       .scaleEffect(playing ? discScale : 1.0)
       .offset(x:playing ? discDX : 0,y:playing ? discDY : 0)
       .animation(morph,value:playing)
       .opacity(playing ? 0 : 1)
       .animation(playing ? .linear(duration:0.01).delay(0.7) : .linear(duration:0.01),value:playing)
     }
     if medium{
      HStack(spacing:14){
       Image(uiImage:entry.disc ?? img).resizable().scaledToFill().frame(width:h*0.92,height:h*0.92).clockHandSpin(period:12)
        .opacity(playing ? 1 : 0)
        .animation(playing ? .easeOut(duration:0.2).delay(0.45) : .easeOut(duration:0.18),value:playing)
       VStack(alignment:.leading,spacing:5){Text(entry.title).font(.system(size:17,weight:.semibold)).foregroundColor(fg).lineLimit(2);Text(entry.subtitle).font(.system(size:13)).foregroundColor(.gray).lineLimit(1);TimeView(entry:entry,size:13)}
        .blur(radius:playing ? 0 : 6)
        .offset(x:playing ? 0 : -8)
        .opacity(playing ? 1 : 0)
        // bridge21: medium text must be fully gone before the cover
        // expands over it (video showed title ghosting on the cover)
        // and only return once the cover has shrunk back to the disc.
        .animation(playing ? .easeOut(duration:0.35).delay(0.35) : .easeIn(duration:0.18),value:playing)
       Spacer()
      }.padding(.horizontal,14).frame(width:w,height:h)
     }else{
      Image(uiImage:entry.disc ?? img).resizable().scaledToFill().frame(width:w*1.5,height:w*1.5)
       .clockHandSpin(period:12)
       .position(x:w/2,y:-w*0.16)
       .opacity(playing ? 1 : 0)
       .animation(playing ? .easeOut(duration:0.2).delay(0.45) : .easeOut(duration:0.18),value:playing)
      VStack(spacing:3){Spacer();Text(entry.title).font(.system(size:13,weight:.medium)).foregroundColor(fg).lineLimit(1);Text(entry.subtitle).font(.system(size:11)).foregroundColor(.gray).lineLimit(1);TimeView(entry:entry,size:12)}.padding(.bottom,12).padding(.horizontal,10)
       .blur(radius:playing ? 0 : 8)
       .offset(y:playing ? 0 : 6)
       .opacity(playing ? 1 : 0)
       .animation(playing ? .easeOut(duration:0.4).delay(0.25) : .easeIn(duration:0.3),value:playing)
     }
    }else{
     // No cover (no artwork, or cover file unreadable): still show
     // song text/time. Bare note hid the title entirely (iOS 26
     // report: white widget, note only, tap opens Coda).
     if medium{
      HStack(spacing:14){Image(systemName:"music.note").font(.system(size:40)).foregroundColor(.gray).frame(width:h*0.92,height:h*0.92);VStack(alignment:.leading,spacing:5){Text(entry.title).font(.system(size:17,weight:.semibold)).foregroundColor(fg).lineLimit(2);Text(entry.subtitle).font(.system(size:13)).foregroundColor(.gray).lineLimit(1);TimeView(entry:entry,size:13)};Spacer()}.padding(.horizontal,14).frame(width:w,height:h)
     }else{
      VStack(spacing:4){Image(systemName:"music.note").font(.system(size:36)).foregroundColor(.gray);Text(entry.title).font(.system(size:13,weight:.medium)).foregroundColor(fg).lineLimit(1);Text(entry.subtitle).font(.system(size:11)).foregroundColor(.gray).lineLimit(1);TimeView(entry:entry,size:12)}.padding(.horizontal,10).frame(width:w,height:h)
     }
    }
    if #available(iOS 17.0,*){
     // bridge26 state-separated tap, full area both states (no layout
     // or animation change): playing -> pause intent in place;
     // paused -> system Link opens Coda via coda-widget://open?play=1,
     // bridge auto-plays on the URL callback.
     if playing || !entry.tapLink{
      Button(intent:TogglePlayIntent()){Color.clear.frame(width:w,height:h)}.buttonStyle(.plain)
     }else{
      Link(destination:URL(string:"coda-widget://open?play=1")!){Color.clear.frame(width:w,height:h)}
     }
    }
   }.frame(width:w,height:h).clipped()
    .modifier(AdaptiveBG(bg:bg))
  }
 }
}
struct AdaptiveBG:ViewModifier{var bg:Color
 func body(content:Content)->some View{
  if #available(iOS 17.0,*){content.containerBackground(bg,for:.widget)}else{content}
 }}
struct CodaWidget:Widget{
 var body:some WidgetConfiguration{
  StaticConfiguration(kind:"CodaPlayerWidget",provider:Provider()){entry in
   WidgetView(entry:entry)
  }.configurationDisplayName("Coda").description("正在播放").supportedFamilies([.systemSmall,.systemMedium]).contentMarginsDisabled()
 }
}
@main struct CodaWidgetBundle:WidgetBundle{var body:some Widget{CodaWidget()}}
