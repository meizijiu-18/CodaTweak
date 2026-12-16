import WidgetKit
import SwiftUI
import AppIntents
let groupID="group.a4cb01159be1f588.1"
@available(iOS 17.0,*)
struct TogglePlayIntent:AudioPlaybackIntent{
 static var title:LocalizedStringResource="播放/暂停"
 func perform()async throws->some IntentResult{
  let d=UserDefaults(suiteName:groupID)
  d?.set(Date().timeIntervalSince1970,forKey:"commandStamp"); d?.synchronize()
  CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
   CFNotificationName("coda.widget.toggle" as CFString),nil,nil,true)
  return .result()
 }
}
struct Entry:TimelineEntry{let date:Date;let title:String;let artist:String;let elapsed:Double;let duration:Double;let playing:Bool;let cover:UIImage?}
struct Provider:TimelineProvider{
 func load(_ date:Date)->Entry{
  let d=UserDefaults(suiteName:groupID)
  let title=d?.string(forKey:"title") ?? "暂无播放"
  let artist=d?.string(forKey:"artist") ?? "Coda"
  let base=d?.double(forKey:"elapsed") ?? 0
  let dur=d?.double(forKey:"duration") ?? 0
  let playing=d?.bool(forKey:"playing") ?? false
  let stamp=d?.double(forKey:"stamp") ?? date.timeIntervalSince1970
  var el=base+(playing ? max(0,date.timeIntervalSince1970-stamp):0)
  if dur>0{el=min(el,dur)}
  var img:UIImage?=nil
  if let dir=FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:groupID){
   let name=d?.string(forKey:"coverName") ?? "cover.jpg"
   if let data=try? Data(contentsOf:dir.appendingPathComponent(name)){img=UIImage(data:data)}
   if img==nil,let data=try? Data(contentsOf:dir.appendingPathComponent("cover.jpg")){img=UIImage(data:data)}
  }
  return Entry(date:date,title:title,artist:artist,elapsed:el,duration:dur,playing:playing,cover:img)
 }
 func placeholder(in context:Context)->Entry{load(Date())}
 func getSnapshot(in context:Context,completion:@escaping(Entry)->Void){completion(load(Date()))}
 func getTimeline(in context:Context,completion:@escaping(Timeline<Entry>)->Void){
  let now=Date();var entries:[Entry]=[]
  for i in 0..<240{entries.append(load(now.addingTimeInterval(Double(i)*0.5)))}
  completion(Timeline(entries:entries,policy:.after(now.addingTimeInterval(120))))
 }
}
func fmt(_ s:Double)->String{let v=max(0,Int(s));return String(format:"%d:%02d",v/60,v%60)}
struct Wave:View{let t:Double;var body:some View{HStack(spacing:2){ForEach(0..<5,id:\.self){i in Capsule().fill(Color.gray).frame(width:2,height:5+abs(sin(t*4+Double(i)))*9)}}.frame(height:14)}}
struct WidgetView:View{
 var entry:Entry
 var body:some View{
  GeometryReader{g in
   let w=g.size.width,h=g.size.height
   ZStack{
    Color(red:0.94,green:0.94,blue:0.94)
    if entry.playing{
     // Playing: rotating vinyl + text (reference style)
     if let img=entry.cover{
      Image(uiImage:img).resizable().scaledToFill().frame(width:w*1.45,height:w*1.45)
       .clipShape(Circle()).rotationEffect(.degrees(entry.elapsed*30))
       .overlay(Circle().stroke(Color.white.opacity(0.55),lineWidth:1))
       .overlay(ZStack{Circle().fill(Color.gray.opacity(0.35)).frame(width:w*0.22,height:w*0.22);Circle().stroke(Color.white.opacity(0.8),lineWidth:2).frame(width:w*0.16,height:w*0.16);Circle().fill(Color(red:0.88,green:0.88,blue:0.88)).frame(width:w*0.09,height:w*0.09)})
       .position(x:w/2,y:-w*0.18)
     } else {
      Image(systemName:"music.note").font(.system(size:44)).foregroundColor(.gray).position(x:w/2,y:h*0.28)
     }
     VStack(spacing:3){
      Spacer()
      Wave(t:entry.date.timeIntervalSince1970)
      Text(entry.artist).font(.system(size:11,design:.monospaced)).foregroundColor(.gray).lineLimit(1)
      Text(entry.title).font(.system(size:13,weight:.medium,design:.monospaced)).foregroundColor(.black).lineLimit(1)
      Capsule().fill(Color.gray).frame(width:18,height:2)
      HStack(spacing:4){Text(fmt(entry.elapsed)).foregroundColor(.black);Text("/").foregroundColor(.gray);Text(fmt(entry.duration)).foregroundColor(.gray)}
       .font(.system(size:12,design:.monospaced))
     }.padding(.horizontal,12).padding(.bottom,12)
    } else {
     // Idle/paused: full-screen cover + play affordance
     if let img=entry.cover{
      Image(uiImage:img).resizable().scaledToFill().frame(width:w,height:h).clipped()
     } else {
      Image(systemName:"music.note").font(.system(size:44)).foregroundColor(.gray).position(x:w/2,y:h*0.4)
      Text(entry.title).font(.system(size:13,weight:.medium,design:.monospaced)).foregroundColor(.black).lineLimit(1)
       .position(x:w/2,y:h*0.72)
     }
     ZStack{
      Circle().fill(Color.black.opacity(0.35)).frame(width:44,height:44)
      Image(systemName:"play.fill").font(.system(size:18)).foregroundColor(.white)
     }.position(x:w/2,y:h-36)
    }
   }.frame(width:w,height:h).clipped()
  }
 }
}
struct CodaWidget:Widget{
 var body:some WidgetConfiguration{
  StaticConfiguration(kind:"CodaPlayerWidget",provider:Provider()){entry in
   if #available(iOS 17.0,*){
    Button(intent:TogglePlayIntent()){WidgetView(entry:entry)}
     .buttonStyle(.plain)
     .containerBackground(.white,for:.widget)
   } else {
    WidgetView(entry:entry)
   }
  }.configurationDisplayName("Coda").description("正在播放").supportedFamilies([.systemSmall])
 }
}
@main struct CodaWidgetBundle:WidgetBundle{var body:some Widget{CodaWidget()}}
