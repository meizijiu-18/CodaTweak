#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <MediaPlayer/MediaPlayer.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#include <string.h>
static NSString *const G=@"group.a4cb01159be1f588.1";
static double launchTime=0; static double lastCommand=0; static double handledStamp=0; static BOOL desiredPlaying=NO; static NSString *lastKey=nil;
static void blog(NSString *msg);
// handledStamp must survive relaunch: command.txt stays in the App Group
// container, and an in-memory stamp resets to 0 on every launch, so an
// already-executed pause command was replayed after relaunch (log: age
// 25.28 / 50.57 desired=0 toggled autoplay back to paused).
static NSURL *groupURL(NSString *name){ NSURL *dir=[[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:G]; return dir?[dir URLByAppendingPathComponent:name]:nil; }
static void loadHandledStamp(void){ NSURL *u=groupURL(@"handled-stamp.txt"); NSString *t=u?[NSString stringWithContentsOfURL:u encoding:NSUTF8StringEncoding error:nil]:nil; double v=[t doubleValue]; if(v>handledStamp) handledStamp=v; }
static void persistHandledStamp(void){ NSURL *u=groupURL(@"handled-stamp.txt"); if(u) [[NSString stringWithFormat:@"%.3f",handledStamp] writeToURL:u atomically:YES encoding:NSUTF8StringEncoding error:nil]; }
static void deleteCommandIfUnchanged(NSString *txt){ NSURL *u=groupURL(@"command.txt"); if(!u) return; NSString *cur=[NSString stringWithContentsOfURL:u encoding:NSUTF8StringEncoding error:nil]; if([cur isEqualToString:txt]) [[NSFileManager defaultManager] removeItemAtURL:u error:nil]; }
static NSString *appStateStr(void){ UIApplicationState st=[UIApplication sharedApplication].applicationState; return st==UIApplicationStateActive?@"active":(st==UIApplicationStateInactive?@"inactive":@"background"); }
static NSString *sharedStateStr(void){ NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:G]; return [NSString stringWithFormat:@"sharedPlaying=%d sharedDesired=%d sharedStamp=%.3f sharedElapsed=%.2f",[d boolForKey:@"playing"],[d boolForKey:@"desiredPlaying"],[d doubleForKey:@"stamp"],[d doubleForKey:@"elapsed"]]; }
static double lastLoggedRate=-999; static NSString *lastLoggedKey=nil;
static NSString *lastReloadSongKey=nil;
static NSString *trueTitle=nil; static NSString *trueArtist=nil; static NSString *trueAlbum=nil; static double trueDur=0;
static NSString *lastRawTitle=nil; static NSString *lastRawArtist=nil;
static NSString *lastLyricLogged=nil; static double prevElapsed=-1; static double prevDur=0;
static NSString *fnvHash(NSData *data){ unsigned long long h=1469598103934665603ULL; const unsigned char *b=data.bytes; for(NSUInteger i=0;i<data.length;i++){h^=b[i]; h*=1099511628211ULL;} return [NSString stringWithFormat:@"%llx",h]; }
extern void CWBReloadWidgetTimelines(void);
extern void CWBLogWidgetConfigs(void);
static int reloadGen=0; static NSString *pendingReloadReason=nil;
static void reloadWNow(NSString *reason, BOOL prevPlaying, BOOL newPlaying){
 // Public WidgetCenter first (bridge already links WidgetKit); private
 // WGWidgetCenter fallback. Verify selectors before calling: bridge5
 // crashed at launch calling reloadTimelinesOfKind: on WGWidgetCenter.
 // Log every request so the next log proves whether a reload was even
 // requested on an in-app pause/play, and through which class/selector.
 @try{
  // WidgetCenter is Swift-only: NSClassFromString(@"WidgetCenter") and
  // WGWidgetCenter/sharedCenter do not exist from ObjC (bridge9 log:
  // center=0x0 responds=0, every reload SKIPPED, provider never loaded
  // on in-app pause/play). Call the Swift shim linked into this dylib.
  blog([NSString stringWithFormat:@"reload req reason=%@ via=swift-shim prevPlaying=%d newPlaying=%d app=%@ %@",reason,prevPlaying,newPlaying,appStateStr(),sharedStateStr()]);
  // stamp fire time so provider log can show wake delay after this reload
  NSUserDefaults *sd=[[NSUserDefaults alloc] initWithSuiteName:G];
  [sd setDouble:[[NSDate date] timeIntervalSince1970] forKey:@"reloadFireStamp"];
  CWBReloadWidgetTimelines();
  blog([NSString stringWithFormat:@"reload sent reason=%@ via=swift-shim",reason]);
 } @catch(id e){ blog([NSString stringWithFormat:@"reload EXCEPTION reason=%@ %@",reason,e]); }
}
static void reloadW(NSString *reason, BOOL prevPlaying, BOOL newPlaying){
 // Coalesce: track change emits rate 1->0->1 and lyric->true title within
 // ~1.3s; bridge10 sent 6 reloads in that window and system never loaded
 // provider afterwards (throttled/ignored). Wait for stability, send ONE.
 // bridge13: manual lock-screen skip relies on this ONE background reload,
 // so fire sooner: song-change 1.0s (cover lands ~0.9s after track detect
 // in bridge11 log; earlier risks stale cover + a second reload),
 // state-flip 0.6s (no cover involved).
 double delay=[reason isEqualToString:@"song-change"]?1.0:0.6;
 int gen=++reloadGen; pendingReloadReason=[reason copy];
 blog([NSString stringWithFormat:@"reload coalesced scheduled gen=%d reason=%@ prevPlaying=%d newPlaying=%d app=%@ fireIn=%.1fs %@",gen,reason,prevPlaying,newPlaying,appStateStr(),delay,sharedStateStr()]);
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(delay*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
   if(gen!=reloadGen){ blog([NSString stringWithFormat:@"reload coalesced superseded gen=%d latest=%d",gen,reloadGen]); return; }
   NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:G];
   blog([NSString stringWithFormat:@"reload coalesced FIRE gen=%d reason=%@ app=%@ %@",gen,pendingReloadReason,appStateStr(),sharedStateStr()]);
   reloadWNow(pendingReloadReason,prevPlaying,[d boolForKey:@"playing"]);
 });
}
static void writeInfo(NSDictionary *info, BOOL forceDesired){
 if(!info) return;
 NSString *rawTitle=info[MPMediaItemPropertyTitle]?:@""; NSString *artist=info[MPMediaItemPropertyArtist]?:@"";
 NSString *album=info[MPMediaItemPropertyAlbumTitle]?:@"";
 double dur=[info[MPMediaItemPropertyPlaybackDuration] doubleValue];
 double el=[info[MPNowPlayingInfoPropertyElapsedPlaybackTime] doubleValue];
 double rate=[info[MPNowPlayingInfoPropertyPlaybackRate] doubleValue];
 BOOL playing=forceDesired?desiredPlaying:(rate>0.01);
 // True-song identity must NOT use title OR artist: Coda 0.1.8
 // lock-screen lyrics rewrite title=lyric line and
 // artist="song \u00b7 artist" on every line, while duration, album and
 // artwork stay the song's (proven in v1.36 lyrics cache logic).
 // bridge11 keyed identity on artist|album|dur, so the first lyric
 // write changed artist, looked like a new track, and cached the
 // lyric line as the true title -- widget kept showing lyrics.
 // Use the v1.36 cache rules instead: new song on first write,
 // duration change >1.5s (tolerance: 229.328->230.110 refinement is
 // the same song), album change, or track-start write (elapsed ~0,
 // no artwork yet, title/artist moved). Same duration+album with
 // moved title/artist = lyric line, suppressed.
 MPMediaItemArtwork *art0=info[MPMediaItemPropertyArtwork];
 UIImage *img0=art0?[art0 imageWithSize:CGSizeMake(600,600)]:nil;
 NSData *jpeg0=img0?UIImageJPEGRepresentation(img0,0.85):nil;
 NSString *artHash=jpeg0?fnvHash(jpeg0):@"noart";
 BOOL hasArtwork = art0 != nil;
 BOOL titleMoved = ![rawTitle isEqualToString:lastRawTitle?:@""];
 BOOL artistMoved = ![artist isEqualToString:lastRawArtist?:@""];
 NSString *reason=nil;
 if(!trueTitle.length) reason=@"first";
 else if(dur>0 && trueDur>0 && fabs(dur-trueDur)>1.5) reason=@"duration";
 else if(album.length && trueAlbum.length && ![album isEqualToString:trueAlbum]) reason=@"album";
 else if(el>=0 && el<=1.0 && !hasArtwork && (titleMoved||artistMoved)) reason=@"track-start";
 else if(prevElapsed>5 && prevDur>0 && prevElapsed>prevDur-8 && el<5 &&
         ![rawTitle isEqualToString:trueTitle] &&
         [artist isEqualToString:trueArtist?:@""]) reason=@"elapsed-reset";
 BOOL trackChanged = reason != nil;
 BOOL identityChanged = trackChanged;
 BOOL elapsedReset = [reason isEqualToString:@"elapsed-reset"] || [reason isEqualToString:@"track-start"];
 NSString *key=[NSString stringWithFormat:@"%@|%@|%@|%.0f",trueTitle?:rawTitle,trueArtist?:artist,trueAlbum?:album,trueDur>0?trueDur:dur];
 if(trackChanged){
   blog([NSString stringWithFormat:@"track-detect reason=%@ identityChanged=%d elapsedReset=%d app=%@ rawTitle=%@ artist=%@ album=%@ dur=%.3f el=%.2f prevEl=%.2f prevDur=%.3f artHash=%@ rate=%.2f",reason,identityChanged,elapsedReset,appStateStr(),rawTitle,artist,album,dur,el,prevElapsed,prevDur,artHash,rate]);
   trueTitle=[rawTitle copy]; trueArtist=[artist copy]; trueAlbum=[album copy];
   if(dur>0) trueDur=dur;
   key=[NSString stringWithFormat:@"%@|%@|%@|%.0f",trueTitle,trueArtist,trueAlbum,trueDur];
 } else {
   if(dur>0 && trueDur<=0) trueDur=dur;
   if((titleMoved||artistMoved) &&
      (![rawTitle isEqualToString:trueTitle] || ![artist isEqualToString:trueArtist?:@""]) &&
      ![rawTitle isEqualToString:lastLyricLogged]){
     lastLyricLogged=[rawTitle copy];
     blog([NSString stringWithFormat:@"lyric-suppressed trueTitle=%@ lyricLine=%@ rawArtist=%@ trueArtist=%@ trueAlbum=%@ dur=%.3f el=%.2f app=%@",trueTitle,rawTitle,artist,trueArtist,trueAlbum,dur,el,appStateStr()]);
   }
 }
 lastRawTitle=[rawTitle copy]; lastRawArtist=[artist copy];
 NSString *title=trueTitle;
 prevElapsed=el; prevDur=dur;
 if(!forceDesired && !trackChanged && CFAbsoluteTimeGetCurrent()-lastCommand<1.5){ blog([NSString stringWithFormat:@"writeInfo SUPPRESSED stale force=%d rate=%.2f playing=%d desired=%d handled=%.3f lastCmdAge=%.2f app=%@ title=%@ elapsed=%.2f %@",forceDesired,rate,playing,desiredPlaying,handledStamp,CFAbsoluteTimeGetCurrent()-lastCommand,appStateStr(),title,el,sharedStateStr()]); return; } // stale pre-toggle write
 lastKey=[key copy];
 NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:G];
 BOOL prevPlaying=[d boolForKey:@"playing"];
 [d setObject:title?:@"" forKey:@"title"]; [d setObject:trueArtist?:@"" forKey:@"artist"]; [d setObject:trueAlbum?:@"" forKey:@"album"];
 [d setDouble:el forKey:@"elapsed"]; [d setDouble:dur forKey:@"duration"];
 [d setBool:playing forKey:@"playing"]; [d setDouble:[NSDate date].timeIntervalSince1970 forKey:@"stamp"];
 BOOL coverChanged=NO;
 if(jpeg0){
   NSString *name=[NSString stringWithFormat:@"cover-%@.jpg",artHash];
   coverChanged=![name isEqualToString:[d stringForKey:@"coverName"]];
   NSURL *url=[[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:G];
   if(url && ![name isEqualToString:[d stringForKey:@"coverName"]]){ [jpeg0 writeToURL:[url URLByAppendingPathComponent:name] atomically:YES]; [d setObject:name forKey:@"coverName"]; }
 }
 [d synchronize];
 if(forceDesired || trackChanged || fabs(rate-lastLoggedRate)>0.01 || ![key isEqualToString:lastLoggedKey]){ blog([NSString stringWithFormat:@"writeInfo force=%d trackChanged=%d rate=%.2f playing=%d desired=%d handled=%.3f lastCmdAge=%.2f app=%@ title=%@ elapsed=%.2f dur=%.0f %@",forceDesired,trackChanged,rate,playing,desiredPlaying,handledStamp,lastCommand?CFAbsoluteTimeGetCurrent()-lastCommand:-1,appStateStr(),title,el,dur,sharedStateStr()]); lastLoggedRate=rate; lastLoggedKey=[key copy]; }
 // Reload ONLY on a real playing-state flip or a real song change
 // (artist|duration|cover; lyric title lines change every few seconds).
 // Reloading on every writeInfo (every lyric line / poll) burns the
 // WidgetKit reload budget, after which the system ignores reloads and
 // in-app pause/play never reaches the provider (log: sharedPlaying
 // flipped, no provider load followed).
 NSString *songKey=key;
 BOOL songChanged=trackChanged || coverChanged;
 if(playing!=prevPlaying || songChanged){
   blog([NSString stringWithFormat:@"state-change prevPlaying=%d newPlaying=%d songChanged=%d coverChanged=%d force=%d rate=%.2f app=%@ title=%@",prevPlaying,playing,songChanged,coverChanged,forceDesired,rate,appStateStr(),title]);
   lastReloadSongKey=[songKey copy];
   reloadW(playing!=prevPlaying?@"state-flip":@"song-change",prevPlaying,playing);
 }
}
static BOOL realPlaying(void);
static int tapToggleCount=0;
static double lastForceRefreshFg=0; static double lastForceRefreshBg=0;
static void forceRefresh(NSString *reason){
 // bridge16: track change in background fires reload while backgrounded
 // and system defers it; returning to foreground sent nothing, so going
 // back to home screen still showed old song (bridge15 log 6064/6068:
 // foreground returns, no reload/provider). Foreground reload executes
 // immediately (log-proven), so force one on foreground return and on
 // resign-active (still foreground-exempt then). Debounce per direction
 // so WillEnterForeground+DidBecomeActive (and Resign+DidEnterBackground)
 // send once, and cancel any pending coalesced reload to avoid doubles.
 double now=CFAbsoluteTimeGetCurrent();
 BOOL fg=[reason isEqualToString:@"foreground-return"];
 double *last=fg?&lastForceRefreshFg:&lastForceRefreshBg;
 if(now-*last<3){ blog([NSString stringWithFormat:@"force-refresh SKIPPED debounce reason=%@ app=%@ %@",reason,appStateStr(),sharedStateStr()]); return; }
 *last=now;
 NSDictionary *info=[MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo;
 if(info) writeInfo(info,NO);
 reloadGen++; // supersede pending coalesced reload
 BOOL playing=realPlaying();
 blog([NSString stringWithFormat:@"force-refresh reason=%@ app=%@ real=%d title=%@ %@",reason,appStateStr(),playing,trueTitle?:@"",sharedStateStr()]);
 reloadWNow(reason,playing,playing);
}
@interface MPNowPlayingInfoCenter(CWB) @end
@implementation MPNowPlayingInfoCenter(CWB)
- (void)cwb_setNowPlayingInfo:(NSDictionary *)info{ if(!info) blog([NSString stringWithFormat:@"nowPlayingWrite nil app=%@ desired=%d handled=%.3f %@",appStateStr(),desiredPlaying,handledStamp,sharedStateStr()]); [self cwb_setNowPlayingInfo:info]; writeInfo(info,NO); }
@end

static void blog(NSString *msg){ @try{ NSURL *dir=[[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:G]; if(!dir)return; NSString *line=[NSString stringWithFormat:@"%.3f %@\n",[NSDate date].timeIntervalSince1970,msg]; NSURL *u=[dir URLByAppendingPathComponent:@"bridge-log.txt"]; if(![[NSFileManager defaultManager] fileExistsAtPath:u.path]){ [line writeToURL:u atomically:YES encoding:NSUTF8StringEncoding error:nil]; return; } NSFileHandle *h=[NSFileHandle fileHandleForWritingAtPath:u.path]; if(!h)return; [h seekToEndOfFile]; [h writeData:[line dataUsingEncoding:NSUTF8StringEncoding]]; [h closeFile]; } @catch(id e){} }
static uint32_t codaImageIndex(void){ uint32_t n=_dyld_image_count(); for(uint32_t i=0;i<n;i++){const char *name=_dyld_get_image_name(i); if(!name)continue; const char *b=strrchr(name,'/'); b=b?b+1:name; if(strcmp(b,"CodaIOS")==0||strstr(name,"CodaIOS.app"))return i;} return 0; }
static const void *fileOffPtr(const struct mach_header_64 *h,uint32_t off,uintptr_t slide){ uintptr_t cur=(uintptr_t)(h+1); for(uint32_t i=0;i<h->ncmds;i++){struct load_command *lc=(struct load_command*)cur; if(lc->cmd==LC_SEGMENT_64){struct segment_command_64 *seg=(struct segment_command_64*)lc; if(off>=seg->fileoff&&off<seg->fileoff+seg->filesize)return (const void*)(seg->vmaddr+(off-seg->fileoff)+slide);} cur+=lc->cmdsize;} return NULL; }
static uintptr_t lookupSym(const char *name){ uint32_t idx=codaImageIndex(); const struct mach_header_64 *h=(const struct mach_header_64*)_dyld_get_image_header(idx); if(!h||h->magic!=MH_MAGIC_64)return 0; uintptr_t slide=(uintptr_t)_dyld_get_image_vmaddr_slide(idx); uintptr_t cur=(uintptr_t)(h+1); struct symtab_command *st=NULL; for(uint32_t i=0;i<h->ncmds;i++){struct load_command *lc=(struct load_command*)cur; if(lc->cmd==LC_SYMTAB){st=(struct symtab_command*)lc;break;} cur+=lc->cmdsize;} if(!st)return 0; const struct nlist_64 *syms=fileOffPtr(h,st->symoff,slide); const char *strs=fileOffPtr(h,st->stroff,slide); if(!syms||!strs)return 0; size_t len=strlen(name); for(uint32_t i=0;i<st->nsyms;i++){const struct nlist_64 *nl=&syms[i]; if(!nl->n_un.n_strx||nl->n_un.n_strx>=st->strsize||!nl->n_value||!nl->n_sect)continue; const char *sn=strs+nl->n_un.n_strx; if(strncmp(sn,name,len)==0&&sn[len]=='\0')return (uintptr_t)nl->n_value+slide;} return 0; }
static BOOL inSeg(uintptr_t a,const char *segName){ uint32_t idx=codaImageIndex(); const struct mach_header_64 *h=(const struct mach_header_64*)_dyld_get_image_header(idx); if(!h)return NO; uintptr_t slide=(uintptr_t)_dyld_get_image_vmaddr_slide(idx); uintptr_t cur=(uintptr_t)(h+1); for(uint32_t i=0;i<h->ncmds;i++){struct load_command *lc=(struct load_command*)cur; if(lc->cmd==LC_SEGMENT_64){struct segment_command_64 *seg=(struct segment_command_64*)lc; if(strncmp(seg->segname,segName,sizeof(seg->segname))==0){uintptr_t s=seg->vmaddr+slide; return a>=s&&a<s+seg->vmsize;}} cur+=lc->cmdsize;} return NO; }
__asm__(".text\n.globl _CWBSwiftCallVoid\n.private_extern _CWBSwiftCallVoid\n_CWBSwiftCallVoid:\n stp x20,x30,[sp,#-16]!\n mov x16,x0\n mov x20,x1\n mov x0,#0\n blr x16\n ldp x20,x30,[sp],#16\n ret\n");
extern void CWBSwiftCallVoid(uintptr_t fn,id self);
static BOOL realPlaying(void){ NSDictionary *info=[MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo; double rate=[info[MPNowPlayingInfoPropertyPlaybackRate] doubleValue]; return rate>0.01; }
static BOOL doToggle(NSString *why){
 uintptr_t storage=lookupSym("_$s8CodaCore13PlayerServiceC6sharedACvpZ");
 uintptr_t toggle=lookupSym("_$s8CodaCore13PlayerServiceC15togglePlayPauseyyF");
 uintptr_t meta=lookupSym("_$s8CodaCore13PlayerServiceCMa");
 blog([NSString stringWithFormat:@"toggle why=%@ storage=%p toggle=%p meta=%p real=%d desired=%d",why,(void*)storage,(void*)toggle,(void*)meta,realPlaying(),desiredPlaying]);
 if(!storage||!toggle||!meta||!(inSeg(storage,"__DATA")||inSeg(storage,"__DATA_CONST"))||!inSeg(toggle,"__TEXT")||!inSeg(meta,"__TEXT")){blog(@"toggle resolve-failed");return NO;}
 void *raw=*(void**)storage; if(!raw){blog(@"toggle svc-nil");return NO;}
 typedef void *(*MetaFn)(long); void *expected=((MetaFn)meta)(0); uintptr_t p=(uintptr_t)raw;
 if((p&0xF)||p<0x100000000ULL||!expected||(*(void**)p!=expected&&*(void**)(p+8)!=expected)){blog(@"toggle svc-invalid");return NO;}
 tapToggleCount++;
 blog([NSString stringWithFormat:@"toggle BEFORE why=%@ real=%d desired=%d app=%@ %@",why,realPlaying(),desiredPlaying,appStateStr(),sharedStateStr()]); CWBSwiftCallVoid(toggle,(__bridge id)raw); blog([NSString stringWithFormat:@"toggle called why=%@ realAfter=%d desired=%d app=%@ %@",why,realPlaying(),desiredPlaying,appStateStr(),sharedStateStr()]); return YES;
}
static void onToggle(CFNotificationCenterRef c,void*o,CFStringRef n,const void*obj,CFDictionaryRef u){
 // Command comes via a file in the App Group container: cross-process
 // NSUserDefaults reads in the app can be stale (cfprefsd cache), which made
 // bridge2 see an old commandStamp and drop every tap in both directions.
 if(launchTime>0 && CFAbsoluteTimeGetCurrent()-launchTime<2.5){ static double lastDeferLog=0; if(CFAbsoluteTimeGetCurrent()-lastDeferLog>1){lastDeferLog=CFAbsoluteTimeGetCurrent(); blog([NSString stringWithFormat:@"cmd DEFERRED launchAge=%.2f app=%@ desired=%d handled=%.3f %@",CFAbsoluteTimeGetCurrent()-launchTime,appStateStr(),desiredPlaying,handledStamp,sharedStateStr()]);} return; } // let launch settle; 1s timer retries pending command
 NSURL *dir=[[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:G];
 NSString *txt=dir?[NSString stringWithContentsOfURL:[dir URLByAppendingPathComponent:@"command.txt"] encoding:NSUTF8StringEncoding error:nil]:nil;
 NSArray *parts=[txt componentsSeparatedByString:@" "];
 if(parts.count<2) return;
 double stamp=[parts[0] doubleValue]; if(stamp<=0) return; loadHandledStamp();
 if(stamp<=handledStamp){ blog([NSString stringWithFormat:@"cmd REPLAY-DROPPED stamp=%.3f handled=%.3f age=%.1f desiredInFile=%d real=%d app=%@ %@",stamp,handledStamp,[NSDate date].timeIntervalSince1970-stamp,[parts[1] boolValue],realPlaying(),appStateStr(),sharedStateStr()]); deleteCommandIfUnchanged(txt); return; } // already executed before relaunch
 handledStamp=stamp; persistHandledStamp(); deleteCommandIfUnchanged(txt); // consume once: never replay
 double launchEpoch=launchTime+978307200.0; if(stamp<launchEpoch-1){ blog([NSString stringWithFormat:@"cmd PRELAUNCH-DROPPED stamp=%.3f launchEpoch=%.3f age=%.1f desiredInFile=%d real=%d app=%@ %@",stamp,launchEpoch,[NSDate date].timeIntervalSince1970-stamp,[parts[1] boolValue],realPlaying(),appStateStr(),sharedStateStr()]); return; } // tap queued while app was dead must not pause autoplay on open
 if([NSDate date].timeIntervalSince1970-stamp>10){ blog([NSString stringWithFormat:@"cmd STALE-DROPPED stamp=%.3f age=%.1f desiredInFile=%d real=%d app=%@ %@",stamp,[NSDate date].timeIntervalSince1970-stamp,[parts[1] boolValue],realPlaying(),appStateStr(),sharedStateStr()]); return; } // stale command must not fight autoplay
 desiredPlaying=[parts[1] boolValue]; lastCommand=CFAbsoluteTimeGetCurrent(); tapToggleCount=0;
 double cmdStamp=stamp;
 dispatch_async(dispatch_get_main_queue(),^{
   // State machine: command carries DESIRED state. Only toggle if real
   // state differs; never blind-toggle (repeated/optimistic taps flipped
   // form without matching song). Verify after, retry once if needed.
   blog([NSString stringWithFormat:@"cmd stamp=%.3f age=%.2f desired=%d real=%d app=%@ %@",cmdStamp,[NSDate date].timeIntervalSince1970-cmdStamp,desiredPlaying,realPlaying(),appStateStr(),sharedStateStr()]);
   { NSURL *au=groupURL(@"ack.txt"); if(au) [[NSString stringWithFormat:@"%.3f",cmdStamp] writeToURL:au atomically:YES encoding:NSUTF8StringEncoding error:nil]; blog([NSString stringWithFormat:@"cmd ack stamp=%.3f",cmdStamp]); }
   if(realPlaying()!=desiredPlaying) doToggle(@"cmd");
   else blog(@"cmd already-desired no-toggle");
   writeInfo([MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo,YES);
   dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.9*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
     if(cmdStamp!=handledStamp) return;
     blog([NSString stringWithFormat:@"verify stamp=%.3f desired=%d real=%d app=%@ %@",cmdStamp,desiredPlaying,realPlaying(),appStateStr(),sharedStateStr()]);
     if(realPlaying()!=desiredPlaying){ doToggle(@"verify-retry"); }
     dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.9*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
       if(cmdStamp!=handledStamp) return;
       // Final write is REAL state, not desired: form must match song.
       { NSDictionary *vi=[MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo; blog([NSString stringWithFormat:@"verify-final stamp=%.3f desired=%d real=%d verdict=%@ toggles=%d rate=%.2f elapsed=%.2f app=%@ %@",cmdStamp,desiredPlaying,realPlaying(),realPlaying()==desiredPlaying?@"MATCH":@"MISMATCH",tapToggleCount,[vi[MPNowPlayingInfoPropertyPlaybackRate] doubleValue],[vi[MPNowPlayingInfoPropertyElapsedPlaybackTime] doubleValue],appStateStr(),sharedStateStr()]); } lastCommand=0; writeInfo([MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo,NO);
     });
   });
 });
}

// Copy-log entry inside plugin settings, added by the bridge only.
// v1.36 file is untouched; this just overlays a button when its settings
// view controller is on screen. Tap copies App Group bridge-log.txt.
@interface CWBLogCopyTarget : NSObject @end
@implementation CWBLogCopyTarget
+ (instancetype)shared{ static CWBLogCopyTarget *o; static dispatch_once_t t; dispatch_once(&t,^{o=[CWBLogCopyTarget new];}); return o; }
- (void)cwbCopyBridgeLog:(UIButton *)btn{
 NSURL *dir=[[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:G];
 NSString *log=dir?[NSString stringWithContentsOfURL:[dir URLByAppendingPathComponent:@"bridge-log.txt"] encoding:NSUTF8StringEncoding error:nil]:nil;
 [UIPasteboard generalPasteboard].string=log.length?log:@"(bridge-log.txt 为空)";
 blog([NSString stringWithFormat:@"copy-log tapped bytes=%lu",(unsigned long)[log dataUsingEncoding:NSUTF8StringEncoding].length]);
 [btn setTitle:@"已复制小组件日志" forState:UIControlStateNormal];
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ [btn setTitle:@"复制小组件日志" forState:UIControlStateNormal]; });
}
- (void)cwbClearBridgeLog:(UIButton *)btn{
 NSURL *dir=[[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:G];
 NSURL *u=dir?[dir URLByAppendingPathComponent:@"bridge-log.txt"]:nil;
 if(u) [[NSFileManager defaultManager] removeItemAtURL:u error:nil];
 blog(@"bridge log cleared");
 [btn setTitle:@"已清空小组件日志" forState:UIControlStateNormal];
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ [btn setTitle:@"清空小组件日志" forState:UIControlStateNormal]; });
}
@end
static UIViewController *cwbFindSettingsVC(UIViewController *vc,int depth){
 if(!vc||depth>12) return nil;
 if([NSStringFromClass(vc.class) isEqualToString:@"CodaPluginSettingsViewController"]) return vc;
 UIViewController *r=cwbFindSettingsVC(vc.presentedViewController,depth+1); if(r) return r;
 for(UIViewController *c in vc.childViewControllers){ r=cwbFindSettingsVC(c,depth+1); if(r) return r; }
 if([vc isKindOfClass:UINavigationController.class]) for(UIViewController *c in [(UINavigationController*)vc viewControllers]){ r=cwbFindSettingsVC(c,depth+1); if(r) return r; }
 if([vc isKindOfClass:UITabBarController.class]) for(UIViewController *c in [(UITabBarController*)vc viewControllers]){ r=cwbFindSettingsVC(c,depth+1); if(r) return r; }
 return nil;
}
static void cwbEnsureCopyLogButton(void){
 @try{
  UIViewController *found=nil;
  for(UIWindow *w in UIApplication.sharedApplication.windows){ found=cwbFindSettingsVC(w.rootViewController,0); if(found) break; }
  if(!found||!found.isViewLoaded||!found.view.window) return;
  UIButton *btn=[found.view viewWithTag:0xC0DA10];
  UIButton *clr=[found.view viewWithTag:0xC0DA11];
  if(!btn){
   btn=[UIButton buttonWithType:UIButtonTypeSystem]; btn.tag=0xC0DA10;
   [btn setTitle:@"复制小组件日志" forState:UIControlStateNormal];
   [btn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
   btn.titleLabel.font=[UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
   btn.backgroundColor=[UIColor colorWithRed:0.925 green:0.286 blue:0.286 alpha:1.0];
   btn.layer.cornerRadius=12; btn.translatesAutoresizingMaskIntoConstraints=NO;
   [btn addTarget:[CWBLogCopyTarget shared] action:@selector(cwbCopyBridgeLog:) forControlEvents:UIControlEventTouchUpInside];
   [found.view addSubview:btn];
   clr=[UIButton buttonWithType:UIButtonTypeSystem]; clr.tag=0xC0DA11;
   [clr setTitle:@"清空小组件日志" forState:UIControlStateNormal];
   [clr setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
   clr.titleLabel.font=[UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
   clr.backgroundColor=[UIColor colorWithRed:0.925 green:0.286 blue:0.286 alpha:1.0];
   clr.layer.cornerRadius=12; clr.translatesAutoresizingMaskIntoConstraints=NO;
   [clr addTarget:[CWBLogCopyTarget shared] action:@selector(cwbClearBridgeLog:) forControlEvents:UIControlEventTouchUpInside];
   [found.view addSubview:clr];
   [NSLayoutConstraint activateConstraints:@[
     [btn.leadingAnchor constraintEqualToAnchor:found.view.safeAreaLayoutGuide.leadingAnchor constant:20],
     [btn.trailingAnchor constraintEqualToAnchor:found.view.safeAreaLayoutGuide.centerXAnchor constant:-6],
     [clr.leadingAnchor constraintEqualToAnchor:found.view.safeAreaLayoutGuide.centerXAnchor constant:6],
     [clr.trailingAnchor constraintEqualToAnchor:found.view.safeAreaLayoutGuide.trailingAnchor constant:-20],
     [btn.bottomAnchor constraintEqualToAnchor:found.view.safeAreaLayoutGuide.bottomAnchor constant:-12],
     [clr.bottomAnchor constraintEqualToAnchor:btn.bottomAnchor],
     [btn.heightAnchor constraintEqualToConstant:44],
     [clr.heightAnchor constraintEqualToConstant:44]]];
   blog(@"copy/clear-log buttons added to plugin settings");
  }
  [found.view bringSubviewToFront:btn];
  if(clr) [found.view bringSubviewToFront:clr];
 } @catch(id e){}
}

__attribute__((constructor)) static void initBridge(void){
 NSString *exe=[NSBundle mainBundle].executablePath.lastPathComponent;
 if(![exe isEqualToString:@"CodaIOS"]) return;
 launchTime=CFAbsoluteTimeGetCurrent();
 Method a=class_getInstanceMethod([MPNowPlayingInfoCenter class],@selector(setNowPlayingInfo:));
 Method b=class_getInstanceMethod([MPNowPlayingInfoCenter class],@selector(cwb_setNowPlayingInfo:));
 if(a&&b) method_exchangeImplementations(a,b);
 loadHandledStamp(); blog([NSString stringWithFormat:@"bridge12 init app=%@ handled=%.3f %@",appStateStr(),handledStamp,sharedStateStr()]);
 for(NSString *nm in @[UIApplicationWillEnterForegroundNotification,UIApplicationDidBecomeActiveNotification,UIApplicationWillResignActiveNotification,UIApplicationDidEnterBackgroundNotification]){ [[NSNotificationCenter defaultCenter] addObserverForName:nm object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n){ NSDictionary *info=[MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo; blog([NSString stringWithFormat:@"lifecycle %@ app=%@ real=%d rate=%.2f desired=%d handled=%.3f lastCmdAge=%.2f title=%@ elapsed=%.2f %@",n.name,appStateStr(),realPlaying(),[info[MPNowPlayingInfoPropertyPlaybackRate] doubleValue],desiredPlaying,handledStamp,lastCommand?CFAbsoluteTimeGetCurrent()-lastCommand:-1,info[MPMediaItemPropertyTitle]?:@"",[info[MPNowPlayingInfoPropertyElapsedPlaybackTime] doubleValue],sharedStateStr()]); if([n.name isEqualToString:UIApplicationWillEnterForegroundNotification]||[n.name isEqualToString:UIApplicationDidBecomeActiveNotification]) forceRefresh(@"foreground-return"); else forceRefresh(@"resign-active"); }]; }
 [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n){ onToggle(NULL,NULL,NULL,NULL,NULL); }];
 CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),NULL,onToggle,CFSTR("coda.widget.toggle"),NULL,CFNotificationSuspensionBehaviorDeliverImmediately);
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ blog([NSString stringWithFormat:@"bridge12 bundle=%@ app=%@",[NSBundle mainBundle].bundleIdentifier?:@"?",appStateStr()]); CWBLogWidgetConfigs(); writeInfo([MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo,NO); });
 // Background next-track: hook may not fire / reload may be coalesced; poll real NowPlaying state.
 [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *t){
   onToggle(NULL,NULL,NULL,NULL,NULL); // picks up pending command file
   cwbEnsureCopyLogButton();
   NSDictionary *info=[MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo; if(!info) return;
   NSString *key=lastKey?:@""; // identity (no lyric title) judged in writeInfo
   BOOL playing=[info[MPNowPlayingInfoPropertyPlaybackRate] doubleValue]>0.01;
   NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:G];
   double el=[info[MPNowPlayingInfoPropertyElapsedPlaybackTime] doubleValue];
   double stored=[d doubleForKey:@"elapsed"]+(playing?MAX(0,[NSDate date].timeIntervalSince1970-[d doubleForKey:@"stamp"]):0);
   BOOL mismatch=playing!=[d boolForKey:@"playing"] || (el<5 && prevElapsed>5); // elapsed snapshot is stale between writes; identity judged in writeInfo hook
   if(mismatch) blog([NSString stringWithFormat:@"poll mismatch keyChanged=%d real=%d sharedPlaying=%d el=%.2f stored=%.2f desired=%d handled=%.3f lastCmdAge=%.2f app=%@ title=%@ %@",![key isEqualToString:lastKey],playing,[d boolForKey:@"playing"],el,stored,desiredPlaying,handledStamp,lastCommand?CFAbsoluteTimeGetCurrent()-lastCommand:-1,appStateStr(),info[MPMediaItemPropertyTitle]?:@"",sharedStateStr()]);
   if(mismatch) writeInfo(info,NO);
 }];
}
