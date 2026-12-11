// Metal 4 command submission for DXMT 0.81.
//
// This library takes the place of DXMT's winemetal.so and loads the original next to it (winemetal-base.so).
// The original sends ordinary Metal messages to the command queue it creates; here that queue is replaced with objects that
// understand the same messages and encode them with MTL4CommandQueue / MTL4CommandBuffer / MTL4ArgumentTable.
// What Metal 3 did by itself and Metal 4 leaves to the caller is done here: residency, order inside blit passes,
// inline constants, presenting. DXMT already synchronises passes with fences, and those carry over as they are.
//
// DXMT_METAL4=0 turns it off, DXMT_METAL4_SAFE=1 adds a full barrier before every pass (slow, for hunting glitches),
// DXMT_METAL4_LOG=1 prints a line of statistics now and then.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <pthread.h>
#import <MetalFX/MetalFX.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <mach/mach_time.h>
#include <os/lock.h>
#include <stdatomic.h>


typedef uint64_t handle_t;

static bool g_safe, g_log;
static const MTLStages kCompute = MTLStageDispatch | MTLStageBlit;

// ---------- what a command buffer needs while the GPU runs it ----------
#define UPLOAD_SIZE (256 * 1024)

@interface M4Slot : NSObject {
@public
  id<MTL4CommandAllocator> allocator;
  NSMutableArray<id<MTL4CommandBuffer>> *buffers;
  unsigned usedBuffers;
  NSMutableArray<id<MTLBuffer>> *uploads;
  unsigned usedUploads;
  size_t uploadOffset;
}
@end
@implementation M4Slot
- (void)dealloc {
  [allocator release]; [buffers release]; [uploads release];
  [super dealloc];
}
@end

// ---------- residency: everything the queue touched lately ----------
typedef struct { id key; id root; uint64_t used, when; } Entry;   // last command buffer and time it was used

typedef struct { id<MTL4ArgumentTable> table; MTLGPUAddress base[31]; } Table;
enum { T_VERTEX, T_FRAGMENT, T_OBJECT, T_MESH, T_COMPUTE, T_COUNT };

@class M4Cmd;
@interface M4Queue : NSObject {
@public
  id<MTLDevice> device;
  id<MTL4CommandQueue> queue;
  id<MTLResidencySet> set;
  os_unfair_lock lock, resLock;
  NSMutableArray<M4Slot *> *freeSlots;
  unsigned slotCount;
  NSMutableSet *layers;
  Entry *entries; size_t cap, count;
  CFMutableDictionaryRef roots;
  bool dirty;
  uint64_t now;
  uint64_t serial;             // number of the command buffer being recorded
  _Atomic uint64_t finished;   // all up to this one are done
  Table tables[T_COUNT];
  uint64_t statDraws, statPasses, statBarriers;
}
- (instancetype)initWithDevice:(id<MTLDevice>)d;
- (void)use:(id)resource;
+ (void)sweepAll;
@end

@interface M4Cmd : NSObject {
@public
  M4Queue *q;
  M4Slot *slot;
  id<MTL4CommandBuffer> cur;
  struct Op { int type; id obj; uint64_t value; double after; } *ops;   // 0 commit, 1 signal, 2 wait, 3 present
  unsigned nops, capops;
  uint64_t serial;
  bool committed;
  _Atomic int status, pending;
  NSError *error;
  double start, end;
  dispatch_group_t done;
}
- (id<MTL4CommandBuffer>)open;
- (void)close;
- (MTLGPUAddress)upload:(const void *)p length:(size_t)n;
@end

static id rootOf(id r) {
  for (;;) {
    id next = nil;
    if ([r conformsToProtocol:@protocol(MTLTexture)]) {
      next = [(id<MTLTexture>)r parentTexture];
      if (!next) next = [(id<MTLTexture>)r buffer];
    }
    if (!next && [r conformsToProtocol:@protocol(MTLResource)]) next = [(id<MTLResource>)r heap];
    if (!next) return r;
    r = next;
  }
}

static inline size_t hashPtr(id p) { uint64_t x = (uint64_t)p >> 4; x *= 0x9E3779B97F4A7C15ull; return x >> 20; }

static os_unfair_lock allLock = OS_UNFAIR_LOCK_INIT;
static M4Queue *all[64];

@implementation M4Queue
- (instancetype)initWithDevice:(id<MTLDevice>)d {
  if (!(self = [super init])) return nil;
  device = [d retain];
  lock = resLock = OS_UNFAIR_LOCK_INIT;
  NSError *err = nil;
  queue = [d newMTL4CommandQueue];
  MTLResidencySetDescriptor *rd = [[MTLResidencySetDescriptor alloc] init];
  rd.initialCapacity = 4096;
  set = [d newResidencySetWithDescriptor:rd error:&err];
  [rd release];
  MTL4ArgumentTableDescriptor *td = [[MTL4ArgumentTableDescriptor alloc] init];
  td.maxBufferBindCount = 31; td.maxTextureBindCount = 32; td.maxSamplerStateBindCount = 16;
  td.initializeBindings = YES;
  for (int i = 0; i < T_COUNT; i++) tables[i].table = [d newArgumentTableWithDescriptor:td error:&err];
  [td release];
  if (!queue || !set || !tables[T_COUNT - 1].table) {
    NSLog(@"DXMT Metal 4: can't create a queue: %@", err);
    [self release];
    return nil;
  }
  [queue addResidencySet:set];
  freeSlots = [NSMutableArray new]; layers = [NSMutableSet new];
  cap = 8192; entries = calloc(cap, sizeof(Entry));
  roots = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
  serial = 1; now = mach_absolute_time();
  os_unfair_lock_lock(&allLock);
  for (int i = 0; i < 64; i++) if (!all[i]) { all[i] = self; break; }
  os_unfair_lock_unlock(&allLock);
  return self;
}
- (void)dealloc {
  os_unfair_lock_lock(&allLock);
  for (int i = 0; i < 64; i++) if (all[i] == self) all[i] = nil;
  os_unfair_lock_unlock(&allLock);
  for (size_t i = 0; i < cap; i++) { [entries[i].key release]; [entries[i].root release]; }
  free(entries);
  if (roots) CFRelease(roots);
  for (int i = 0; i < T_COUNT; i++) [tables[i].table release];
  [freeSlots release]; [layers release]; [set release]; [queue release]; [device release];
  [super dealloc];
}
- (void)rebuild:(size_t)newCap {
  Entry *old = entries; size_t oldCap = cap;
  entries = calloc(newCap, sizeof(Entry)); cap = newCap; count = 0;
  for (size_t i = 0; i < oldCap; i++) if (old[i].key) {
    size_t h = hashPtr(old[i].key) & (cap - 1);
    while (entries[h].key) h = (h + 1) & (cap - 1);
    entries[h] = old[i]; count++;
  }
  free(old);
}
- (void)use:(id)r {
  if (!r) return;
  os_unfair_lock_lock(&resLock);
  size_t h = hashPtr(r) & (cap - 1);
  while (entries[h].key) {
    if (entries[h].key == r) { entries[h].used = serial; entries[h].when = now; os_unfair_lock_unlock(&resLock); return; }
    h = (h + 1) & (cap - 1);
  }
  id root = rootOf(r);
  entries[h] = (Entry){[r retain], [root retain], serial, now};
  uintptr_t n = (uintptr_t)CFDictionaryGetValue(roots, root);
  CFDictionarySetValue(roots, root, (void *)(n + 1));
  if (!n) { [set addAllocation:(id<MTLAllocation>)root]; dirty = true; }
  if (++count * 2 > cap) [self rebuild:cap * 2];
  os_unfair_lock_unlock(&resLock);
}
// What the GPU is done with and nothing has used for a while is let go, or the games' textures would never be freed.
- (void)sweep {
  static mach_timebase_info_data_t tb;
  if (!tb.denom) mach_timebase_info(&tb);
  uint64_t age = 500000000ull * tb.denom / tb.numer, t = mach_absolute_time(), done = atomic_load(&finished);
  id *dead = NULL; size_t nd = 0, cd = 0;       // released after the lock: a resource's last release can take its time
  os_unfair_lock_lock(&resLock);
  for (size_t i = 0; i < cap; i++) {
    Entry *e = &entries[i];
    if (!e->key || e->used > done || e->when + age > t) continue;
    uintptr_t n = (uintptr_t)CFDictionaryGetValue(roots, e->root);
    if (n <= 1) { CFDictionaryRemoveValue(roots, e->root); [set removeAllocation:(id<MTLAllocation>)e->root]; dirty = true; }
    else CFDictionarySetValue(roots, e->root, (void *)(n - 1));
    if (nd + 2 > cd) dead = realloc(dead, sizeof(id) * (cd = cd ? cd * 2 : 64));
    dead[nd++] = e->key; dead[nd++] = e->root;
    *e = (Entry){0};
  }
  if (nd) { [self rebuild:cap]; [set commit]; dirty = false; }
  os_unfair_lock_unlock(&resLock);
  for (size_t i = 0; i < nd; i++) [dead[i] release];
  free(dead);
}
// All queues, as the one that uploads textures goes quiet after loading and would keep what it used.
+ (void)sweepAll {
  M4Queue *qs[64]; int n = 0;
  os_unfair_lock_lock(&allLock);
  for (int i = 0; i < 64; i++) if (all[i]) qs[n++] = [all[i] retain];
  os_unfair_lock_unlock(&allLock);
  for (int i = 0; i < n; i++) { [qs[i] sweep]; [qs[i] release]; }
}
- (M4Slot *)takeSlot {
  os_unfair_lock_lock(&lock);
  M4Slot *s = [[freeSlots lastObject] retain];
  if (s) [freeSlots removeLastObject];
  os_unfair_lock_unlock(&lock);
  if (!s) {
    s = [M4Slot new]; slotCount++;
    s->allocator = [device newCommandAllocator];
    s->buffers = [NSMutableArray new]; s->uploads = [NSMutableArray new];
  }
  return s;
}
- (void)giveSlot:(M4Slot *)s {
  [s->allocator reset];
  s->usedBuffers = s->usedUploads = 0; s->uploadOffset = 0;
  os_unfair_lock_lock(&lock);
  [freeSlots addObject:s];
  os_unfair_lock_unlock(&lock);
  [s release];
}
- (id)commandBuffer {
  M4Cmd *c = [[M4Cmd alloc] init];
  c->q = [self retain];
  c->slot = [self takeSlot];
  return [c autorelease];
}
- (id)commandBufferWithUnretainedReferences { return [self commandBuffer]; }
- (void)addResidencySet:(id<MTLResidencySet>)s { [queue addResidencySet:s]; }
- (void)removeResidencySet:(id<MTLResidencySet>)s { [queue removeResidencySet:s]; }
- (id)device { return device; }
- (void)setLabel:(NSString *)l {}
- (NSString *)label { return @"DXMT Metal 4"; }
@end

// ---------- passes ----------
@interface M4Encoder : NSObject { @public M4Cmd *cmd; M4Queue *q; id<MTL4CommandEncoder> any; }
@end
@implementation M4Encoder
- (void)dealloc { [cmd release]; [any release]; [super dealloc]; }
- (void)setLabel:(NSString *)l { any.label = l; }
- (void)endEncoding { [any endEncoding]; }
- (void)pushDebugGroup:(NSString *)s { [any pushDebugGroup:s]; }
- (void)popDebugGroup { [any popDebugGroup]; }
- (void)insertDebugSignpost:(NSString *)s { [any insertDebugSignpost:s]; }
- (id)device { return q->device; }
@end

static inline void bindBuf(M4Queue *q, int t, id<MTLBuffer> b, NSUInteger offset, NSUInteger i) {
  Table *tb = &q->tables[t];
  if (i >= 31) return;
  if (b) [q use:b];
  tb->base[i] = b ? b.gpuAddress : 0;
  [tb->table setAddress:b ? tb->base[i] + offset : 0 atIndex:i];
}
static inline void rebind(M4Queue *q, int t, NSUInteger offset, NSUInteger i) {
  Table *tb = &q->tables[t];
  if (i < 31) [tb->table setAddress:tb->base[i] + offset atIndex:i];
}
static inline MTLGPUAddress at(M4Queue *q, id<MTLBuffer> b, NSUInteger offset) { [q use:b]; return b.gpuAddress + offset; }

@interface M4Render : M4Encoder { @public id<MTL4RenderCommandEncoder> e; }
@end
@implementation M4Render
- (void)useResource:(id)r usage:(MTLResourceUsage)u stages:(MTLRenderStages)s { [q use:r]; }
- (void)useResource:(id)r usage:(MTLResourceUsage)u { [q use:r]; }
- (void)useHeap:(id)h { [q use:h]; }
- (void)setVertexBuffer:(id<MTLBuffer>)b offset:(NSUInteger)o atIndex:(NSUInteger)i { bindBuf(q, T_VERTEX, b, o, i); }
- (void)setFragmentBuffer:(id<MTLBuffer>)b offset:(NSUInteger)o atIndex:(NSUInteger)i { bindBuf(q, T_FRAGMENT, b, o, i); }
- (void)setObjectBuffer:(id<MTLBuffer>)b offset:(NSUInteger)o atIndex:(NSUInteger)i { bindBuf(q, T_OBJECT, b, o, i); }
- (void)setMeshBuffer:(id<MTLBuffer>)b offset:(NSUInteger)o atIndex:(NSUInteger)i { bindBuf(q, T_MESH, b, o, i); }
- (void)setVertexBufferOffset:(NSUInteger)o atIndex:(NSUInteger)i { rebind(q, T_VERTEX, o, i); }
- (void)setFragmentBufferOffset:(NSUInteger)o atIndex:(NSUInteger)i { rebind(q, T_FRAGMENT, o, i); }
- (void)setObjectBufferOffset:(NSUInteger)o atIndex:(NSUInteger)i { rebind(q, T_OBJECT, o, i); }
- (void)setMeshBufferOffset:(NSUInteger)o atIndex:(NSUInteger)i { rebind(q, T_MESH, o, i); }
- (void)setFragmentBytes:(const void *)p length:(NSUInteger)n atIndex:(NSUInteger)i {
  [q->tables[T_FRAGMENT].table setAddress:[cmd upload:p length:n] atIndex:i];
}
- (void)setFragmentTexture:(id<MTLTexture>)t atIndex:(NSUInteger)i {
  [q use:t];
  [q->tables[T_FRAGMENT].table setTexture:t ? t.gpuResourceID : (MTLResourceID){0} atIndex:i];
}
- (void)setTriangleFillMode:(MTLTriangleFillMode)m { [e setTriangleFillMode:m]; }
- (void)setCullMode:(MTLCullMode)m { [e setCullMode:m]; }
- (void)setDepthClipMode:(MTLDepthClipMode)m { [e setDepthClipMode:m]; }
- (void)setDepthBias:(float)b slopeScale:(float)s clamp:(float)c { [e setDepthBias:b slopeScale:s clamp:c]; }
- (void)setFrontFacingWinding:(MTLWinding)w { [e setFrontFacingWinding:w]; }
- (void)setViewports:(const MTLViewport *)v count:(NSUInteger)n { [e setViewports:v count:n]; }
- (void)setViewport:(MTLViewport)v { [e setViewport:v]; }
- (void)setScissorRects:(const MTLScissorRect *)r count:(NSUInteger)n { [e setScissorRects:r count:n]; }
- (void)setScissorRect:(MTLScissorRect)r { [e setScissorRect:r]; }
- (void)setRenderPipelineState:(id<MTLRenderPipelineState>)p { [e setRenderPipelineState:p]; }
- (void)setDepthStencilState:(id<MTLDepthStencilState>)d { [e setDepthStencilState:d]; }
- (void)setStencilReferenceValue:(uint32_t)v { [e setStencilReferenceValue:v]; }
- (void)setBlendColorRed:(float)r green:(float)g blue:(float)b alpha:(float)a { [e setBlendColorRed:r green:g blue:b alpha:a]; }
- (void)setVisibilityResultMode:(MTLVisibilityResultMode)m offset:(NSUInteger)o { [e setVisibilityResultMode:m offset:o]; }
- (void)drawPrimitives:(MTLPrimitiveType)t vertexStart:(NSUInteger)s vertexCount:(NSUInteger)n instanceCount:(NSUInteger)ic baseInstance:(NSUInteger)bi {
  q->statDraws++;
  [e drawPrimitives:t vertexStart:s vertexCount:n instanceCount:ic baseInstance:bi];
}
- (void)drawIndexedPrimitives:(MTLPrimitiveType)t indexCount:(NSUInteger)n indexType:(MTLIndexType)it indexBuffer:(id<MTLBuffer>)b
            indexBufferOffset:(NSUInteger)o instanceCount:(NSUInteger)ic baseVertex:(NSInteger)bv baseInstance:(NSUInteger)bi {
  q->statDraws++;
  NSUInteger len = b.length;
  if (o >= len) return;
  [e drawIndexedPrimitives:t indexCount:n indexType:it indexBuffer:at(q, b, o) indexBufferLength:len - o
             instanceCount:ic baseVertex:bv baseInstance:bi];
}
- (void)drawPrimitives:(MTLPrimitiveType)t indirectBuffer:(id<MTLBuffer>)b indirectBufferOffset:(NSUInteger)o {
  q->statDraws++;
  [e drawPrimitives:t indirectBuffer:at(q, b, o)];
}
- (void)drawIndexedPrimitives:(MTLPrimitiveType)t indexType:(MTLIndexType)it indexBuffer:(id<MTLBuffer>)b indexBufferOffset:(NSUInteger)o
               indirectBuffer:(id<MTLBuffer>)ib indirectBufferOffset:(NSUInteger)io {
  q->statDraws++;
  NSUInteger len = b.length;
  if (o >= len) return;
  [e drawIndexedPrimitives:t indexType:it indexBuffer:at(q, b, o) indexBufferLength:len - o indirectBuffer:at(q, ib, io)];
}
- (void)drawMeshThreadgroups:(MTLSize)g threadsPerObjectThreadgroup:(MTLSize)o threadsPerMeshThreadgroup:(MTLSize)m {
  q->statDraws++;
  [e drawMeshThreadgroups:g threadsPerObjectThreadgroup:o threadsPerMeshThreadgroup:m];
}
- (void)drawMeshThreadgroupsWithIndirectBuffer:(id<MTLBuffer>)b indirectBufferOffset:(NSUInteger)off
                   threadsPerObjectThreadgroup:(MTLSize)o threadsPerMeshThreadgroup:(MTLSize)m {
  q->statDraws++;
  [e drawMeshThreadgroupsWithIndirectBuffer:at(q, b, off) threadsPerObjectThreadgroup:o threadsPerMeshThreadgroup:m];
}
- (void)memoryBarrierWithScope:(MTLBarrierScope)s afterStages:(MTLRenderStages)a beforeStages:(MTLRenderStages)b {
  q->statBarriers++;
  [e barrierAfterEncoderStages:(MTLStages)a beforeEncoderStages:(MTLStages)b visibilityOptions:MTL4VisibilityOptionDevice];
}
- (void)updateFence:(id<MTLFence>)f afterStages:(MTLRenderStages)s { [e updateFence:f afterEncoderStages:(MTLStages)s]; }
- (void)waitForFence:(id<MTLFence>)f beforeStages:(MTLRenderStages)s { [e waitForFence:f beforeEncoderStages:(MTLStages)s]; }
- (void)dispatchThreadsPerTile:(MTLSize)s { [e dispatchThreadsPerTile:s]; }
- (void)executeCommandsInBuffer:(id<MTLIndirectCommandBuffer>)b withRange:(NSRange)r { [q use:b]; [e executeCommandsInBuffer:b withRange:r]; }
@end

@interface M4Compute : M4Encoder { @public id<MTL4ComputeCommandEncoder> e; bool serial, ran; }
@end
@implementation M4Compute
- (void)order {
  if (serial && ran) {
    q->statBarriers++;
    [e barrierAfterEncoderStages:kCompute beforeEncoderStages:kCompute visibilityOptions:MTL4VisibilityOptionDevice];
  }
  ran = true;
}
- (void)useResource:(id)r usage:(MTLResourceUsage)u { [q use:r]; }
- (void)useHeap:(id)h { [q use:h]; }
- (void)setComputePipelineState:(id<MTLComputePipelineState>)p { [e setComputePipelineState:p]; }
- (void)setBuffer:(id<MTLBuffer>)b offset:(NSUInteger)o atIndex:(NSUInteger)i { bindBuf(q, T_COMPUTE, b, o, i); }
- (void)setBufferOffset:(NSUInteger)o atIndex:(NSUInteger)i { rebind(q, T_COMPUTE, o, i); }
- (void)setBytes:(const void *)p length:(NSUInteger)n atIndex:(NSUInteger)i {
  [q->tables[T_COMPUTE].table setAddress:[cmd upload:p length:n] atIndex:i];
}
- (void)setTexture:(id<MTLTexture>)t atIndex:(NSUInteger)i {
  [q use:t];
  [q->tables[T_COMPUTE].table setTexture:t ? t.gpuResourceID : (MTLResourceID){0} atIndex:i];
}
- (void)dispatchThreadgroups:(MTLSize)g threadsPerThreadgroup:(MTLSize)t { [self order]; [e dispatchThreadgroups:g threadsPerThreadgroup:t]; }
- (void)dispatchThreads:(MTLSize)g threadsPerThreadgroup:(MTLSize)t { [self order]; [e dispatchThreads:g threadsPerThreadgroup:t]; }
- (void)dispatchThreadgroupsWithIndirectBuffer:(id<MTLBuffer>)b indirectBufferOffset:(NSUInteger)o threadsPerThreadgroup:(MTLSize)t {
  [self order];
  [e dispatchThreadgroupsWithIndirectBuffer:at(q, b, o) threadsPerThreadgroup:t];
}
- (void)memoryBarrierWithScope:(MTLBarrierScope)s {
  q->statBarriers++;
  [e barrierAfterEncoderStages:kCompute beforeEncoderStages:kCompute visibilityOptions:MTL4VisibilityOptionDevice];
}
- (void)updateFence:(id<MTLFence>)f { [e updateFence:f afterEncoderStages:kCompute]; }
- (void)waitForFence:(id<MTLFence>)f { [e waitForFence:f beforeEncoderStages:kCompute]; }
- (void)executeCommandsInBuffer:(id<MTLIndirectCommandBuffer>)b withRange:(NSRange)r { [self order]; [q use:b]; [e executeCommandsInBuffer:b withRange:r]; }
@end

// Copies: Metal 3 ran them one after another, Metal 4 runs them all at once, so two that touch the same thing get a barrier between them.
@interface M4Blit : M4Encoder { @public id<MTL4ComputeCommandEncoder> e; id rd[24], wr[24]; unsigned nr, nw; }
@end
@implementation M4Blit
- (void)read:(id)s write:(id)d {
  if (s) [q use:s];
  [q use:d];
  id rs = s ? rootOf(s) : nil, rdst = rootOf(d);
  bool clash = nr >= 24 || nw >= 24;
  for (unsigned i = 0; i < nw && !clash; i++) clash = wr[i] == rs || wr[i] == rdst;
  for (unsigned i = 0; i < nr && !clash; i++) clash = rd[i] == rdst;
  if (clash) {
    q->statBarriers++;
    [e barrierAfterEncoderStages:kCompute beforeEncoderStages:kCompute visibilityOptions:MTL4VisibilityOptionDevice];
    nr = nw = 0;
  }
  if (rs && (!nr || rd[nr - 1] != rs)) rd[nr++] = rs;
  wr[nw++] = rdst;
}
- (void)copyFromBuffer:(id<MTLBuffer>)s sourceOffset:(NSUInteger)so toBuffer:(id<MTLBuffer>)d destinationOffset:(NSUInteger)o size:(NSUInteger)n {
  [self read:s write:d];
  [e copyFromBuffer:s sourceOffset:so toBuffer:d destinationOffset:o size:n];
}
- (void)copyFromBuffer:(id<MTLBuffer>)s sourceOffset:(NSUInteger)so sourceBytesPerRow:(NSUInteger)br sourceBytesPerImage:(NSUInteger)bi
            sourceSize:(MTLSize)sz toTexture:(id<MTLTexture>)d destinationSlice:(NSUInteger)ds destinationLevel:(NSUInteger)dl destinationOrigin:(MTLOrigin)o {
  [self read:s write:d];
  [e copyFromBuffer:s sourceOffset:so sourceBytesPerRow:br sourceBytesPerImage:bi sourceSize:sz toTexture:d destinationSlice:ds
   destinationLevel:dl destinationOrigin:o];
}
- (void)copyFromBuffer:(id<MTLBuffer>)s sourceOffset:(NSUInteger)so sourceBytesPerRow:(NSUInteger)br sourceBytesPerImage:(NSUInteger)bi
            sourceSize:(MTLSize)sz toTexture:(id<MTLTexture>)d destinationSlice:(NSUInteger)ds destinationLevel:(NSUInteger)dl
     destinationOrigin:(MTLOrigin)o options:(MTLBlitOption)opt {
  [self read:s write:d];
  [e copyFromBuffer:s sourceOffset:so sourceBytesPerRow:br sourceBytesPerImage:bi sourceSize:sz toTexture:d destinationSlice:ds
   destinationLevel:dl destinationOrigin:o options:opt];
}
- (void)copyFromTexture:(id<MTLTexture>)s sourceSlice:(NSUInteger)ss sourceLevel:(NSUInteger)sl sourceOrigin:(MTLOrigin)so sourceSize:(MTLSize)sz
               toBuffer:(id<MTLBuffer>)d destinationOffset:(NSUInteger)o destinationBytesPerRow:(NSUInteger)br destinationBytesPerImage:(NSUInteger)bi {
  [self read:s write:d];
  [e copyFromTexture:s sourceSlice:ss sourceLevel:sl sourceOrigin:so sourceSize:sz toBuffer:d destinationOffset:o
      destinationBytesPerRow:br destinationBytesPerImage:bi];
}
- (void)copyFromTexture:(id<MTLTexture>)s sourceSlice:(NSUInteger)ss sourceLevel:(NSUInteger)sl sourceOrigin:(MTLOrigin)so sourceSize:(MTLSize)sz
               toBuffer:(id<MTLBuffer>)d destinationOffset:(NSUInteger)o destinationBytesPerRow:(NSUInteger)br destinationBytesPerImage:(NSUInteger)bi
                options:(MTLBlitOption)opt {
  [self read:s write:d];
  [e copyFromTexture:s sourceSlice:ss sourceLevel:sl sourceOrigin:so sourceSize:sz toBuffer:d destinationOffset:o
      destinationBytesPerRow:br destinationBytesPerImage:bi options:opt];
}
- (void)copyFromTexture:(id<MTLTexture>)s sourceSlice:(NSUInteger)ss sourceLevel:(NSUInteger)sl sourceOrigin:(MTLOrigin)so sourceSize:(MTLSize)sz
              toTexture:(id<MTLTexture>)d destinationSlice:(NSUInteger)ds destinationLevel:(NSUInteger)dl destinationOrigin:(MTLOrigin)o {
  [self read:s write:d];
  [e copyFromTexture:s sourceSlice:ss sourceLevel:sl sourceOrigin:so sourceSize:sz toTexture:d destinationSlice:ds destinationLevel:dl destinationOrigin:o];
}
- (void)copyFromTexture:(id<MTLTexture>)s toTexture:(id<MTLTexture>)d { [self read:s write:d]; [e copyFromTexture:s toTexture:d]; }
- (void)generateMipmapsForTexture:(id<MTLTexture>)t { [self read:nil write:t]; [e generateMipmapsForTexture:t]; }
- (void)fillBuffer:(id<MTLBuffer>)b range:(NSRange)r value:(uint8_t)v { [self read:nil write:b]; [e fillBuffer:b range:r value:v]; }
- (void)resetCommandsInBuffer:(id<MTLIndirectCommandBuffer>)b withRange:(NSRange)r { [self read:nil write:b]; [e resetCommandsInBuffer:b withRange:r]; }
- (void)updateFence:(id<MTLFence>)f { [e updateFence:f afterEncoderStages:kCompute]; }
- (void)waitForFence:(id<MTLFence>)f { [e waitForFence:f beforeEncoderStages:kCompute]; }
@end

// ---------- timestamps ----------
@interface M4Counter : NSObject { @public id<MTL4CounterHeap> heap; double toNs; }
@end
@implementation M4Counter
- (void)dealloc { [heap release]; [super dealloc]; }
- (NSData *)resolveCounterRange:(NSRange)r {
  NSMutableData *d = [[[heap resolveCounterRange:r] mutableCopy] autorelease];
  uint64_t *v = d.mutableBytes;
  for (size_t i = 0; i < d.length / 8; i++) v[i] = v[i] * toNs;
  return d;
}
@end

// ---------- command buffer ----------
// With DXMT_METAL4_LOG=1: how evenly frames come, every 5 seconds.
static int cmpf(const void *a, const void *b) { float x = *(const float *)a, y = *(const float *)b; return x < y ? -1 : x > y; }
static void frameStats(void) {
  static os_unfair_lock l = OS_UNFAIR_LOCK_INIT;
  static float ms[4096]; static int n, slow; static double last, from;
  double t = CACurrentMediaTime();
  os_unfair_lock_lock(&l);
  if (last && n < 4096) { ms[n] = (t - last) * 1000; if (ms[n++] > 50) slow++; }
  last = t;
  if (!from) from = t;
  if (t - from >= 5 && n) {
    qsort(ms, n, sizeof *ms, cmpf);
    NSLog(@"FRAMES %.1f fps, median %.1f ms, 95%% %.1f, 99%% %.1f, worst %.0f, over 50 ms: %d", n / (t - from), ms[n / 2], ms[n * 95 / 100], ms[n * 99 / 100], ms[n - 1], slow);
    n = slow = 0; from = t;
  }
  os_unfair_lock_unlock(&l);
}

@implementation M4Cmd
- (instancetype)init {
  if ((self = [super init])) { done = dispatch_group_create(); dispatch_group_enter(done); }
  return self;
}
- (void)dealloc {
  if (!committed) {
    if (cur) [cur endCommandBuffer];
    if (slot) [q giveSlot:slot];
    for (unsigned i = 0; i < nops; i++) [ops[i].obj release];
    dispatch_group_leave(done);
  }
  free(ops);
  dispatch_release(done);
  [error release]; [q release];
  [super dealloc];
}
- (void)op:(int)type obj:(id)o value:(uint64_t)v after:(double)a {
  if (nops == capops) ops = realloc(ops, sizeof(*ops) * (capops = capops ? capops * 2 : 8));
  ops[nops++] = (struct Op){type, [o retain], v, a};
}
- (id<MTL4CommandBuffer>)open {
  if (!cur) {
    if (slot->usedBuffers == slot->buffers.count) {
      id b = [q->device newCommandBuffer];
      [slot->buffers addObject:b];
      [b release];
    }
    cur = slot->buffers[slot->usedBuffers++];
    [cur beginCommandBufferWithAllocator:slot->allocator];
  }
  return cur;
}
- (void)close {
  if (!cur) return;
  [cur endCommandBuffer];
  [self op:0 obj:cur value:0 after:0];
  cur = nil;
}
- (MTLGPUAddress)upload:(const void *)p length:(size_t)n {
  size_t need = (n + 255) & ~(size_t)255;
  if (need > UPLOAD_SIZE) return 0;
  if (!slot->usedUploads || slot->uploadOffset + need > UPLOAD_SIZE) {
    if (slot->usedUploads == slot->uploads.count) {
      id b = [q->device newBufferWithLength:UPLOAD_SIZE options:MTLResourceStorageModeShared | MTLResourceHazardTrackingModeUntracked];
      [slot->uploads addObject:b];
      [b release];
    }
    slot->usedUploads++; slot->uploadOffset = 0;
  }
  id<MTLBuffer> b = slot->uploads[slot->usedUploads - 1];
  [q use:b];
  memcpy((char *)b.contents + slot->uploadOffset, p, n);
  MTLGPUAddress a = b.gpuAddress + slot->uploadOffset;
  slot->uploadOffset += need;
  return a;
}
- (id)start:(M4Encoder *)enc with:(id<MTL4CommandEncoder>)e {
  if (!e) { [enc release]; return nil; }
  enc->cmd = [self retain]; enc->q = q; enc->any = [e retain];
  q->statPasses++;
  if (g_safe) [e barrierAfterQueueStages:MTLStageAll beforeStages:MTLStageAll visibilityOptions:MTL4VisibilityOptionDevice];
  return [enc autorelease];
}
- (id)blitCommandEncoder {
  M4Blit *b = [M4Blit new];
  b->e = [[self open] computeCommandEncoder];
  return [self start:b with:b->e];
}
- (id)computeCommandEncoderWithDispatchType:(MTLDispatchType)t {
  M4Compute *c = [M4Compute new];
  c->e = [[self open] computeCommandEncoder];
  c->serial = t == MTLDispatchTypeSerial;
  [c->e setArgumentTable:q->tables[T_COMPUTE].table];
  return [self start:c with:c->e];
}
- (id)computeCommandEncoder { return [self computeCommandEncoderWithDispatchType:MTLDispatchTypeSerial]; }
- (id)renderCommandEncoderWithDescriptor:(MTLRenderPassDescriptor *)d {
  MTL4RenderPassDescriptor *p = [[MTL4RenderPassDescriptor alloc] init];
  for (unsigned i = 0; i < 8; i++) {
    MTLRenderPassColorAttachmentDescriptor *c = d.colorAttachments[i];
    if (!c.texture) continue;
    p.colorAttachments[i] = c;
    [q use:c.texture]; [q use:c.resolveTexture];
  }
  if (d.depthAttachment.texture) { p.depthAttachment = d.depthAttachment; [q use:d.depthAttachment.texture]; [q use:d.depthAttachment.resolveTexture]; }
  if (d.stencilAttachment.texture) { p.stencilAttachment = d.stencilAttachment; [q use:d.stencilAttachment.texture]; [q use:d.stencilAttachment.resolveTexture]; }
  p.defaultRasterSampleCount = d.defaultRasterSampleCount;
  p.renderTargetArrayLength = d.renderTargetArrayLength;
  p.renderTargetWidth = d.renderTargetWidth;
  p.renderTargetHeight = d.renderTargetHeight;
  if (d.tileWidth && d.tileHeight) { p.tileWidth = d.tileWidth; p.tileHeight = d.tileHeight; }
  if (d.visibilityResultBuffer) { p.visibilityResultBuffer = d.visibilityResultBuffer; [q use:d.visibilityResultBuffer]; }
  M4Render *r = [M4Render new];
  r->e = [[self open] renderCommandEncoderWithDescriptor:p];
  [p release];
  [r->e setArgumentTable:q->tables[T_VERTEX].table atStages:MTLRenderStageVertex];
  [r->e setArgumentTable:q->tables[T_FRAGMENT].table atStages:MTLRenderStageFragment];
  [r->e setArgumentTable:q->tables[T_OBJECT].table atStages:MTLRenderStageObject];
  [r->e setArgumentTable:q->tables[T_MESH].table atStages:MTLRenderStageMesh];
  return [self start:r with:r->e];
}
- (void)timestamp:(M4Counter *)c index:(uint64_t)i { [[self open] writeTimestampIntoHeap:c->heap atIndex:i]; }
- (void)encodeSignalEvent:(id<MTLEvent>)ev value:(uint64_t)v { [self close]; [self op:1 obj:ev value:v after:0]; }
- (void)encodeWaitForEvent:(id<MTLEvent>)ev value:(uint64_t)v { [self close]; [self op:2 obj:ev value:v after:0]; }
- (void)presentDrawable:(id)d { [self op:3 obj:d value:0 after:0]; }
- (void)presentDrawable:(id)d afterMinimumDuration:(CFTimeInterval)t { [self op:3 obj:d value:0 after:t]; }
- (void)finish:(id<MTL4CommitFeedback>)f {
  @synchronized(self) {
    if (f.error && !error) error = [f.error retain];
    if (f && (!start || f.GPUStartTime < start)) start = f.GPUStartTime;
    if (f && f.GPUEndTime > end) end = f.GPUEndTime;
  }
  if (atomic_fetch_sub(&pending, 1) != 1) return;
  if (error) NSLog(@"DXMT Metal 4: GPU error: %@", error);
  [q giveSlot:slot];
  slot = nil;
  uint64_t was = atomic_load(&q->finished);
  while (was < serial && !atomic_compare_exchange_weak(&q->finished, &was, serial)) {}
  atomic_store(&status, error ? MTLCommandBufferStatusError : MTLCommandBufferStatusCompleted);
  dispatch_group_leave(done);
}
- (void)commit {
  bool any = cur != nil;
  for (unsigned i = 0; i < nops && !any; i++) any = ops[i].type == 0;
  if (!any) [self open];        // something to wait for
  [self close];
  committed = true;
  serial = q->serial++;
  q->now = mach_absolute_time();
  if ((serial & 63) == 0) [M4Queue sweepAll];
  os_unfair_lock_lock(&q->resLock);
  if (q->dirty) { [q->set commit]; q->dirty = false; }
  os_unfair_lock_unlock(&q->resLock);
  if (g_log && (serial & 1023) == 0) {
    uint64_t alloc = 0, up = 0;
    os_unfair_lock_lock(&q->lock);
    for (M4Slot *f in q->freeSlots) { alloc += [f->allocator allocatedSize]; up += f->uploads.count * UPLOAD_SIZE; }
    unsigned total = q->slotCount, idle = (unsigned)q->freeSlots.count;
    os_unfair_lock_unlock(&q->lock);
    NSLog(@"DXMT Metal 4: %llu command buffers, %llu passes, %llu draws, %llu barriers, %zu resources %.0f MB, device %.0f MB, %u slots (%u idle: commands %.0f MB, constants %.0f MB)",
          serial, q->statPasses, q->statDraws, q->statBarriers, q->count, q->set.allocatedSize / 1048576.0,
          [q->device currentAllocatedSize] / 1048576.0, total, idle, alloc / 1048576.0, up / 1048576.0);
  }
  int n = 0;
  for (unsigned i = 0; i < nops; i++) n += ops[i].type == 0;
  atomic_store(&pending, n);
  atomic_store(&status, MTLCommandBufferStatusCommitted);
  for (unsigned i = 0; i < nops; i++) if (ops[i].type == 3) {
    CAMetalLayer *l = [(id<CAMetalDrawable>)ops[i].obj layer];
    if (l && ![q->layers containsObject:l]) { [q->layers addObject:l]; [q->queue addResidencySet:l.residencySet]; }
    [q->queue waitForDrawable:ops[i].obj];
  }
  for (unsigned i = 0; i < nops; i++) {
    switch (ops[i].type) {
    case 0: {
      id<MTL4CommandBuffer> b = ops[i].obj;
      MTL4CommitOptions *o = [[MTL4CommitOptions alloc] init];
      [self retain];
      [o addFeedbackHandler:^(id<MTL4CommitFeedback> f) { [self finish:f]; [self release]; }];
      [q->queue commit:&b count:1 options:o];
      [o release];
      break;
    }
    case 1: [q->queue signalEvent:ops[i].obj value:ops[i].value]; break;
    case 2: [q->queue waitForEvent:ops[i].obj value:ops[i].value]; break;
    }
  }
  for (unsigned i = 0; i < nops; i++) {
    if (ops[i].type == 3) {
      id<CAMetalDrawable> d = ops[i].obj;
      [q->queue signalDrawable:d];
      if (g_log) frameStats();
      if (ops[i].after > 0) [d presentAfterMinimumDuration:ops[i].after];
      else [d present];
    }
    [ops[i].obj release];
  }
  nops = 0;
}
- (void)waitUntilCompleted { dispatch_group_wait(done, DISPATCH_TIME_FOREVER); }
- (NSUInteger)status { return atomic_load(&status); }
- (NSError *)error { return error; }
- (id)logs { return nil; }
- (double)GPUStartTime { return start; }
- (double)GPUEndTime { return end; }
- (double)kernelStartTime { return start; }
- (double)kernelEndTime { return end; }
- (id)device { return q->device; }
- (id)commandQueue { return q; }
- (void)setLabel:(NSString *)l {}
@end

// ---------- MetalFX ----------
@interface M4Scaler : NSObject { @public id inner; }
@end
@implementation M4Scaler
- (void)dealloc { [inner release]; [super dealloc]; }
- (id)forwardingTargetForSelector:(SEL)s { return inner; }
- (BOOL)respondsToSelector:(SEL)s { return [super respondsToSelector:s] || [inner respondsToSelector:s]; }
- (void)encodeToCommandBuffer:(M4Cmd *)c {
  id<MTLFXTemporalScalerBase> t = inner;
  [c->q use:t.colorTexture]; [c->q use:t.outputTexture];
  if ([inner respondsToSelector:@selector(depthTexture)]) { [c->q use:t.depthTexture]; [c->q use:t.motionTexture]; [c->q use:t.exposureTexture]; }
  [inner encodeToCommandBuffer:[c open]];
}
@end

static id wrapScaler(id descriptor, id<MTLDevice> dev, SEL sel) {
  static id<MTL4Compiler> compiler;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    MTL4CompilerDescriptor *cd = [[MTL4CompilerDescriptor alloc] init];
    compiler = [dev newCompilerWithDescriptor:cd error:NULL];
    [cd release];
  });
  id made = ((id (*)(id, SEL, id, id))objc_msgSend)(descriptor, sel, dev, compiler);
  if (!made) return nil;
  M4Scaler *s = [M4Scaler new];
  s->inner = made;
  return s;
}
static id newSpatial(id self, SEL _cmd, id dev) { return wrapScaler(self, dev, @selector(newSpatialScalerWithDevice:compiler:)); }
static id newTemporal(id self, SEL _cmd, id dev) { return wrapScaler(self, dev, @selector(newTemporalScalerWithDevice:compiler:)); }

// ---------- DXMT's calls that make or name Metal 3 objects ----------
struct newqueue { handle_t device; uint64_t arg; handle_t ret; };
static int (*base_newqueue)(void *);
static int m4_newqueue(void *obj) {
  struct newqueue *p = obj;
  id<MTLDevice> d = (id<MTLDevice>)p->device;
  M4Queue *q = [[M4Queue alloc] initWithDevice:d];
  if (!q) return base_newqueue(obj);
  NSLog(@"DXMT Metal 4: queue on %@%s", d.name, g_safe ? ", safe mode" : "");
  p->ret = (handle_t)q;
  return 0;
}
struct newcounter { handle_t device; uint32_t count, shared; handle_t ret; };
static int m4_newcounter(void *obj) {
  struct newcounter *p = obj;
  id<MTLDevice> d = (id<MTLDevice>)p->device;
  MTL4CounterHeapDescriptor *desc = [[MTL4CounterHeapDescriptor alloc] init];
  desc.type = MTL4CounterHeapTypeTimestamp; desc.count = p->count;
  id heap = [d newCounterHeapWithDescriptor:desc error:NULL];
  [desc release];
  if (!heap) { p->ret = 0; return 0; }
  M4Counter *c = [M4Counter new];
  c->heap = heap;
  c->toNs = 1e9 / (double)[d queryTimestampFrequency];
  p->ret = (handle_t)c;
  return 0;
}
struct sample { handle_t buffer; uint64_t start, end; };
struct blitsample { handle_t cmdbuf; union { struct sample *ptr; uint64_t pad; } at; uint64_t n; handle_t ret; };
static int m4_blitsample(void *obj) {
  struct blitsample *p = obj;
  M4Cmd *c = (M4Cmd *)p->cmdbuf;
  for (uint64_t i = 0; i < p->n; i++)
    if (p->at.ptr[i].buffer && p->at.ptr[i].start != ~0ull) [c timestamp:(M4Counter *)p->at.ptr[i].buffer index:p->at.ptr[i].start];
  p->ret = (handle_t)[c blitCommandEncoder];
  return 0;
}

#define CALLS 146      // DXMT 0.81
__attribute__((visibility("default"))) const void *__wine_unix_call_funcs[CALLS];
__attribute__((visibility("default"))) const void *__wine_unix_call_wow64_funcs[CALLS];

// DXMT keeps every shader of the game taken apart in memory (about 1 GB in CS2), though that is needed only while it is
// being translated, and not at all when the translation is cached. Here only the last few stay, the rest are kept as
// the game gave them and taken apart again if needed. DXMT_SHADER_KEEP=0 turns this off.
typedef int32_t (*Call)(void *);
static Call b64[CALLS], b32[CALLS];
typedef struct Shader { struct Shader *prev, *next; void *code, *real; size_t size; int users; pthread_mutex_t lock; } Shader;
static Shader g_lru = {&g_lru, &g_lru};   // those with .real and no users, oldest first
static int g_kept, g_keep = 64;
static pthread_mutex_t g_lruLock = PTHREAD_MUTEX_INITIALIZER;
struct init64 { const void *code; size_t size; void **shader; void *refl; void **err; int ret; };
struct init32 { uint32_t code, size, shader, refl, err; int ret; };

static void killReal(void *real) { struct { void *s; } p = {real}; b64[75](&p); }
static void unlinkSh(Shader *s) {
  if (!s->next) return;
  s->prev->next = s->next; s->next->prev = s->prev; s->next = s->prev = NULL; g_kept--;
}
static void *useSh(Shader *s) {
  if (!s) return NULL;
  pthread_mutex_lock(&g_lruLock);
  s->users++;
  unlinkSh(s);
  pthread_mutex_unlock(&g_lruLock);
  pthread_mutex_lock(&s->lock);
  if (!s->real) {
    uint64_t refl[512]; void *err = NULL;
    struct init64 p = {s->code, s->size, &s->real, refl, &err, 0};
    b64[74](&p);
    if (p.ret) { NSLog(@"DXMT: a shader could not be read again"); s->real = NULL; }
  }
  void *r = s->real;
  pthread_mutex_unlock(&s->lock);
  return r;
}
static void doneSh(Shader *s) {
  if (!s) return;
  void *old = NULL;
  pthread_mutex_lock(&g_lruLock);
  if (!--s->users && s->real) {
    s->prev = g_lru.prev; s->next = &g_lru; s->prev->next = s; g_lru.prev = s;
    if (++g_kept > g_keep) { Shader *o = g_lru.next; unlinkSh(o); old = o->real; o->real = NULL; }
  }
  pthread_mutex_unlock(&g_lruLock);
  if (old) killReal(old);
}
static int32_t sh_init(void *args, BOOL wow) {
  struct init64 *a = args; struct init32 *w = args;
  const void *code = wow ? (void *)(uintptr_t)w->code : a->code;
  size_t size = wow ? w->size : a->size;
  void **out = wow ? (void **)(uintptr_t)w->shader : a->shader;
  int32_t st = (wow ? b32 : b64)[74](args);
  if (st || (wow ? w->ret : a->ret) || !out || !*out) return st;
  Shader *s = calloc(1, sizeof *s);
  s->code = malloc(size); memcpy(s->code, code, s->size = size);
  s->real = *out; s->users = 1;
  pthread_mutex_init(&s->lock, NULL);
  *out = s;
  doneSh(s);
  return st;
}
static int32_t sh_init64(void *a) { return sh_init(a, NO); }
static int32_t sh_init32(void *a) { return sh_init(a, YES); }
static int32_t sh_destroy(void *a) {
  Shader *s = *(Shader **)a;
  if (!s) return 0;
  pthread_mutex_lock(&g_lruLock); unlinkSh(s); pthread_mutex_unlock(&g_lruLock);
  if (s->real) killReal(s->real);
  pthread_mutex_destroy(&s->lock);
  free(s->code); free(s);
  return 0;
}
// the shaders come first in every one of these calls, as 64-bit values even in 32-bit games
static int32_t sh_with(Call c, void **a, int n) {
  Shader *s[2] = {a[0], n > 1 ? a[1] : NULL};
  for (int i = 0; i < n; i++) a[i] = useSh(s[i]);
  int32_t st = c(a);
  for (int i = 0; i < n; i++) { a[i] = s[i]; doneSh(s[i]); }
  return st;
}
#define SH(i, n) static int32_t sh64_##i(void *a) { return sh_with(b64[i], a, n); } static int32_t sh32_##i(void *a) { return sh_with(b32[i], a, n); }
SH(76, 1) SH(81, 2) SH(82, 2) SH(84, 2) SH(85, 2) SH(88, 1)
static void shaderSetup(void) {
  const char *v = getenv("DXMT_SHADER_KEEP");
  if (v && (g_keep = atoi(v)) < 1) return;
  memcpy(b64, __wine_unix_call_funcs, sizeof b64);
  memcpy(b32, __wine_unix_call_wow64_funcs, sizeof b32);
#define P(i) __wine_unix_call_funcs[i] = sh64_##i; __wine_unix_call_wow64_funcs[i] = sh32_##i;
  P(76) P(81) P(82) P(84) P(85) P(88)
  __wine_unix_call_funcs[74] = sh_init64; __wine_unix_call_wow64_funcs[74] = sh_init32;
  __wine_unix_call_funcs[75] = __wine_unix_call_wow64_funcs[75] = sh_destroy;
}

// DXMT_VRAM_MB: the video memory games are told about. On a Mac it comes out of the same 8 GB as everything else.
static uint64_t g_vram;
static int32_t told_vram(void *a) {
  ((struct { uint64_t handle, ret; } *)a)->ret = g_vram;
  return 0;
}

__attribute__((constructor)) static void setup(void) {
  Dl_info me;
  dladdr(&setup, &me);
  char path[4096];
  strlcpy(path, me.dli_fname, sizeof path);
  strlcpy(strrchr(path, '/') + 1, "winemetal-base.so", 64);
  void *base = dlopen(path, RTLD_NOW | RTLD_LOCAL);
  if (!base) { fprintf(stderr, "DXMT Metal 4: %s\n", dlerror()); return; }
  memcpy(__wine_unix_call_funcs, dlsym(base, "__wine_unix_call_funcs"), sizeof __wine_unix_call_funcs);
  memcpy(__wine_unix_call_wow64_funcs, dlsym(base, "__wine_unix_call_wow64_funcs"), sizeof __wine_unix_call_wow64_funcs);
  const char *v = getenv("DXMT_VRAM_MB");
  if (v && atoi(v) >= 512) {
    g_vram = (uint64_t)atoi(v) << 20;
    __wine_unix_call_funcs[5] = __wine_unix_call_wow64_funcs[5] = told_vram;
    NSLog(@"DXMT: video memory %s MB", v);
  }
  shaderSetup();
  v = getenv("DXMT_METAL4");
  if (v && !strcmp(v, "0")) return;
  g_safe = (v = getenv("DXMT_METAL4_SAFE")) && *v == '1';
  g_log = (v = getenv("DXMT_METAL4_LOG")) && *v == '1';
  @autoreleasepool {
    id<MTLDevice> d = MTLCreateSystemDefaultDevice();
    BOOL ok = [d supportsFamily:MTLGPUFamilyMetal4];
    [d release];
    if (!ok) { fprintf(stderr, "DXMT Metal 4: this Mac doesn't have it, using Metal 3\n"); return; }
  }
  base_newqueue = __wine_unix_call_funcs[9];
  const void **f[] = {__wine_unix_call_funcs, __wine_unix_call_wow64_funcs};
  for (int i = 0; i < 2; i++) { f[i][9] = m4_newqueue; f[i][127] = m4_newcounter; f[i][129] = m4_blitsample; }
  class_replaceMethod([MTLFXSpatialScalerDescriptor class], @selector(newSpatialScalerWithDevice:), (IMP)newSpatial, "@@:@");
  class_replaceMethod([MTLFXTemporalScalerDescriptor class], @selector(newTemporalScalerWithDevice:), (IMP)newTemporal, "@@:@");
}
