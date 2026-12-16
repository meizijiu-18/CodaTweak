#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <MediaPlayer/MediaPlayer.h>
#import <objc/runtime.h>
#import <dlfcn.h>
static NSString *const G=@"group.a4cb01159be1f588.1";
static double lastCommand=0; static double handledStamp=0; static BOOL desiredPlaying=NO; static NSString *lastKey=nil;
static void reloadW(void){ Class c=NSClassFromString(@"WGWidgetCenter"); id center=[c performSelector:@selector(sharedCenter)]; [center performSelector:@selector(reloadAllTimelines)]; }
static void writeInfo(NSDictionary *info, BOOL forceDesired){
 if(!info) return;
 NSString *title=info[MPMediaItemPropertyTitle]?:@""; NSString *artist=info[MPMediaItemPropertyArtist]?:@"";
 double dur=[info[MPMediaItemPropertyPlaybackDuration] doubleValue];
 double el=[info[MPNowPlayingInfoPropertyElapsedPlaybackTime] doubleValue];
 double rate=[info[MPNowPlayingInfoPropertyPlaybackRate] doubleValue];
 BOOL playing=forceDesired?desiredPlaying:(rate>0.01);
 NSString *key=[NSString stringWithFormat:@"%@|%@|%.0f",title,artist,dur];
 BOOL trackChanged=![key isEqualToString:lastKey];
 if(!forceDesired && !trackChanged && CFAbsoluteTimeGetCurrent()-lastCommand<1.5) return; // stale pre-toggle write
 lastKey=[key copy];
 NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:G];
 [d setObject:title forKey:@"title"]; [d setObject:artist forKey:@"artist"];
 [d setDouble:el forKey:@"elapsed"]; [d setDouble:dur forKey:@"duration"];
 [d setBool:playing forKey:@"playing"]; [d setDouble:[NSDate date].timeIntervalSince1970 forKey:@"stamp"];
 MPMediaItemArtwork *art=info[MPMediaItemPropertyArtwork];
 UIImage *img=art?[art imageWithSize:CGSizeMake(600,600)]:nil;
 if(img){
   NSString *name=[NSString stringWithFormat:@"cover-%lu.jpg",(unsigned long)key.hash];
   NSURL *url=[[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:G];
   if(url){ [UIImageJPEGRepresentation(img,0.85) writeToURL:[url URLByAppendingPathComponent:name] atomically:YES]; [d setObject:name forKey:@"coverName"]; }
 }
 [d synchronize]; reloadW();
}
@interface MPNowPlayingInfoCenter(CWB) @end
@implementation MPNowPlayingInfoCenter(CWB)
- (void)cwb_setNowPlayingInfo:(NSDictionary *)info{ [self cwb_setNowPlayingInfo:info]; writeInfo(info,NO); }
@end
static void onToggle(CFNotificationCenterRef c,void*o,CFStringRef n,const void*obj,CFDictionaryRef u){
 // Command comes via a file in the App Group container: cross-process
 // NSUserDefaults reads in the app can be stale (cfprefsd cache), which made
 // bridge2 see an old commandStamp and drop every tap in both directions.
 NSURL *dir=[[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:G];
 NSString *txt=dir?[NSString stringWithContentsOfURL:[dir URLByAppendingPathComponent:@"command.txt"] encoding:NSUTF8StringEncoding error:nil]:nil;
 NSArray *parts=[txt componentsSeparatedByString:@" "];
 if(parts.count<2) return;
 double stamp=[parts[0] doubleValue]; if(stamp<=0||stamp==handledStamp) return; handledStamp=stamp; if([NSDate date].timeIntervalSince1970-stamp>60) return; // stale command from before relaunch
 desiredPlaying=[parts[1] boolValue]; lastCommand=CFAbsoluteTimeGetCurrent();
 dispatch_async(dispatch_get_main_queue(),^{
   // Toggle unconditionally once per command. Do NOT gate on the rate in
   // nowPlayingInfo: Coda's stored rate can be stale, which also dropped taps.
   typedef id (*SharedFn)(void); typedef void (*ToggleFn)(id);
   SharedFn shared=(SharedFn)dlsym(RTLD_DEFAULT,"_$s8CodaCore13PlayerServiceC6sharedACvpZ");
   ToggleFn toggle=(ToggleFn)dlsym(RTLD_DEFAULT,"_$s8CodaCore13PlayerServiceC15togglePlayPauseyyF");
   if(shared&&toggle){ id svc=shared(); if(svc) toggle(svc); }
   writeInfo([MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo,YES);
   dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.6*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
     writeInfo([MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo,NO);
   });
 });
}
__attribute__((constructor)) static void initBridge(void){
 NSString *exe=[NSBundle mainBundle].executablePath.lastPathComponent;
 if(![exe isEqualToString:@"CodaIOS"]) return;
 Method a=class_getInstanceMethod([MPNowPlayingInfoCenter class],@selector(setNowPlayingInfo:));
 Method b=class_getInstanceMethod([MPNowPlayingInfoCenter class],@selector(cwb_setNowPlayingInfo:));
 if(a&&b) method_exchangeImplementations(a,b);
 [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n){ onToggle(NULL,NULL,NULL,NULL,NULL); }];
 CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),NULL,onToggle,CFSTR("coda.widget.toggle"),NULL,CFNotificationSuspensionBehaviorDeliverImmediately);
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ writeInfo([MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo,NO); });
 // Background next-track: hook may not fire / reload may be coalesced; poll real NowPlaying state.
 [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer *t){
   onToggle(NULL,NULL,NULL,NULL,NULL); // picks up pending command file
   NSDictionary *info=[MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo; if(!info) return;
   NSString *key=[NSString stringWithFormat:@"%@|%@|%.0f",info[MPMediaItemPropertyTitle]?:@"",info[MPMediaItemPropertyArtist]?:@"",[info[MPMediaItemPropertyPlaybackDuration] doubleValue]];
   BOOL playing=[info[MPNowPlayingInfoPropertyPlaybackRate] doubleValue]>0.01;
   NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:G];
   double el=[info[MPNowPlayingInfoPropertyElapsedPlaybackTime] doubleValue];
   double stored=[d doubleForKey:@"elapsed"]+(playing?MAX(0,[NSDate date].timeIntervalSince1970-[d doubleForKey:@"stamp"]):0);
   if(![key isEqualToString:lastKey] || playing!=[d boolForKey:@"playing"] || fabs(el-stored)>4) writeInfo(info,NO);
 }];
}
