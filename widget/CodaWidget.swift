
import WidgetKit
import SwiftUI
let groupID="group.wow.caicai.coda.widget"
struct Entry:TimelineEntry{let date:Date;let title:String;let artist:String;let elapsed:Double;let duration:Double;let playing:Bool;let cover:UIImage?;let phase:Double}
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
  if let url=FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:groupID)?.appendingPathComponent("cover.jpg"),let data=try? Data(contentsOf:url){img=UIImage(data:data)}
  return Entry(date:date,title:title,artist:artist,elapsed:el,duration:dur,playing:playing,cover:img,phase:date.timeIntervalSince1970.truncatingRemainder(dividingBy:8))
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
struct Wave:View{let t:Double;let playing:Bool;var body:some View{HStack(spacing:2){ForEach(0..<5,id:\.self){i in Capsule().fill(Color.gray).frame(width:2,height:playing ? 5+abs(sin(t*4+Double(i)))*9:4)}}.frame(height:14)}}
struct WidgetView:View{
 var entry:Entry
 var body:some View{
  GeometryReader{g in
   let w=g.size.width,h=g.size.height
   let full = entry.phase>=5 && entry.phase<7
   let flip = entry.phase>=4.5 && entry.phase<5 ? (entry.phase-4.5)*2 : (entry.phase>=7 && entry.phase<7.5 ? 1-(entry.phase-7)*2 : (full ? 1:0))
   ZStack{
    Color(red:0.94,green:0.94,blue:0.94)
    if let img=entry.cover{
     Image(uiImage:img).resizable().scaledToFill().frame(width:w,height:h).clipped().opacity(flip)
     // rotating disc: oversized circle cropped by widget top
     Image(uiImage:img).resizable().scaledToFill().frame(width:w*1.45,height:w*1.45)
      .clipShape(Circle()).rotationEffect(.degrees(entry.playing ? entry.elapsed*30:0))
      .overlay(Circle().stroke(Color.white.opacity(0.55),lineWidth:1))
      .overlay(ZStack{Circle().fill(Color.gray.opacity(0.35)).frame(width:w*0.22,height:w*0.22);Circle().stroke(Color.white.opacity(0.8),lineWidth:2).frame(width:w*0.16,height:w*0.16);Circle().fill(Color(red:0.88,green:0.88,blue:0.88)).frame(width:w*0.09,height:w*0.09)})
      .position(x:w/2,y:-w*0.18).opacity(1-flip)
      .rotation3DEffect(.degrees(flip*55),axis:(x:1,y:0,z:0))
    } else {
     Image(systemName:"music.note").font(.system(size:44)).foregroundColor(.gray).position(x:w/2,y:h*0.28)
    }
    VStack(spacing:3){
     Spacer()
     Wave(t:entry.date.timeIntervalSince1970,playing:entry.playing)
     Text(entry.artist).font(.system(size:11,design:.monospaced)).foregroundColor(.gray).lineLimit(1)
     Text(entry.title).font(.system(size:13,weight:.medium,design:.monospaced)).foregroundColor(.black).lineLimit(1)
     Capsule().fill(Color.gray).frame(width:18,height:2)
     HStack(spacing:4){Text(fmt(entry.elapsed)).foregroundColor(.black);Text("/").foregroundColor(.gray);Text(fmt(entry.duration)).foregroundColor(.gray)}
      .font(.system(size:12,design:.monospaced))
    }.padding(.horizontal,12).padding(.bottom,12).opacity(1-flip)
   }.frame(width:w,height:h).clipped()
  }
 }
}
struct CodaWidget:Widget{
 var body:some WidgetConfiguration{
  StaticConfiguration(kind:"CodaPlayerWidget",provider:Provider()){entry in
   if #available(iOS 17.0,*){WidgetView(entry:entry).containerBackground(.white,for:.widget)}
   else{WidgetView(entry:entry)}
  }.configurationDisplayName("Coda 播放器").description("正在播放").supportedFamilies([.systemSmall])
 }
}
@main struct CodaWidgetBundle:WidgetBundle{var body:some Widget{CodaWidget()}}
