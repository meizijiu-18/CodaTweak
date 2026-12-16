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
static double lastCommand=0; static double handledStamp=0; static BOOL desiredPlaying=NO; static NSString *lastKey=nil;
static void blog(NSString *msg);
static void reloadW(void){ Class c=NSClassFromString(@"WGWidgetCenter"); if(!c)c=NSClassFromString(@"WidgetKit.WidgetCenter"); id center=c?[c performSelector:@selector(sharedCenter)]:nil; if(!center){blog(@"reload no-center");return;} SEL kindSel=@selector(reloadTimelinesOfKind:); if([center respondsToSelector:kindSel]) [center performSelector:kindSel withObject:@"CodaPlayerWidget"]; if([center respondsToSelector:@selector(reloadAllTimelines)]) [center performSelector:@selector(reloadAllTimelines)]; }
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

static void blog(NSString *msg){ NSURL *dir=[[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:G]; if(!dir)return; NSString *line=[NSString stringWithFormat:@"%.3f %@\n",[NSDate date].timeIntervalSince1970,msg]; NSURL *u=[dir URLByAppendingPathComponent:@"bridge-log.txt"]; NSFileHandle *h=[NSFileHandle fileHandleForWritingAtPath:u.path]; if(!h){[line writeToURL:u atomically:YES encoding:NSUTF8StringEncoding error:nil];return;} [h seekToEndOfFile]; [h writeData:[line dataUsingEncoding:NSUTF8StringEncoding]]; [h closeFile]; }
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
 CWBSwiftCallVoid(toggle,(__bridge id)raw); blog(@"toggle called"); return YES;
}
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
 double cmdStamp=stamp;
 dispatch_async(dispatch_get_main_queue(),^{
   // State machine: command carries DESIRED state. Only toggle if real
   // state differs; never blind-toggle (repeated/optimistic taps flipped
   // form without matching song). Verify after, retry once if needed.
   blog([NSString stringWithFormat:@"cmd stamp=%.3f desired=%d real=%d",cmdStamp,desiredPlaying,realPlaying()]);
   if(realPlaying()!=desiredPlaying) doToggle(@"cmd");
   else blog(@"cmd already-desired no-toggle");
   writeInfo([MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo,YES);
   dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.9*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
     if(cmdStamp!=handledStamp) return;
     blog([NSString stringWithFormat:@"verify desired=%d real=%d",desiredPlaying,realPlaying()]);
     if(realPlaying()!=desiredPlaying){ doToggle(@"verify-retry"); }
     dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.9*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
       if(cmdStamp!=handledStamp) return;
       // Final write is REAL state, not desired: form must match song.
       lastCommand=0; writeInfo([MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo,NO);
     });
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
 [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *t){
   onToggle(NULL,NULL,NULL,NULL,NULL); // picks up pending command file
   NSDictionary *info=[MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo; if(!info) return;
   NSString *key=[NSString stringWithFormat:@"%@|%@|%.0f",info[MPMediaItemPropertyTitle]?:@"",info[MPMediaItemPropertyArtist]?:@"",[info[MPMediaItemPropertyPlaybackDuration] doubleValue]];
   BOOL playing=[info[MPNowPlayingInfoPropertyPlaybackRate] doubleValue]>0.01;
   NSUserDefaults *d=[[NSUserDefaults alloc] initWithSuiteName:G];
   double el=[info[MPNowPlayingInfoPropertyElapsedPlaybackTime] doubleValue];
   double stored=[d doubleForKey:@"elapsed"]+(playing?MAX(0,[NSDate date].timeIntervalSince1970-[d doubleForKey:@"stamp"]):0);
   if(![key isEqualToString:lastKey] || playing!=[d boolForKey:@"playing"] || fabs(el-stored)>1) writeInfo(info,NO);
 }];
}
