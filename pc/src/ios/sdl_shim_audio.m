/* sdl_shim_audio.m - SDL2 shim for iOS 6 armv7: SDL_OpenAudioDevice /
 * SDL_PauseAudioDevice / SDL_CloseAudioDevice on top of AudioQueue.
 *
 * One output device at a time (device id 1). Three AudioQueue buffers are
 * kept in flight; each time one is returned by the queue, the SDL-style
 * spec.callback is invoked on the AudioQueue thread to refill it.
 * Only signed 16-bit little-endian PCM is supported (the only format the game
 * requests); a different request is coerced to AUDIO_S16SYS.
 *
 * Built without ARC.
 */
#ifdef PC_IOS

#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#include <pthread.h>
#include <stdio.h>

#include "SDL.h"

int SDL_SetError(const char* fmt, ...);   /* sdl_shim.m */

#define PC_IOS_AUDIO_NUM_BUFFERS  3
#define PC_IOS_AUDIO_DEVICE_ID    1u

typedef struct {
    AudioQueueRef       queue;
    AudioQueueBufferRef buffers[PC_IOS_AUDIO_NUM_BUFFERS];
    SDL_AudioSpec       spec;
    UInt32              buffer_bytes;
    int                 primed;
    int                 running;
    volatile int        closing;
} PCIosAudioDevice;

static PCIosAudioDevice* s_audio_dev = NULL;
static pthread_mutex_t   s_audio_lock = PTHREAD_MUTEX_INITIALIZER;
static int               s_session_ready = 0;

/* ------------------------------------------------------------------------
 * AVAudioSession (basic setup)
 * ---------------------------------------------------------------------- */
static void pc_ios_audio_session_setup(void) {
    if (s_session_ready) return;
    @autoreleasepool {
        AVAudioSession* session = [AVAudioSession sharedInstance];
        NSError* err = nil;
        /* Ambient: mixes with other audio and respects the silent switch. */
        if (![session setCategory:AVAudioSessionCategoryAmbient error:&err]) {
            fprintf(stderr, "[AUDIO] setCategory failed: %s\n",
                    err ? [[err localizedDescription] UTF8String] : "?");
        }
        err = nil;
        if (![session setActive:YES error:&err]) {
            fprintf(stderr, "[AUDIO] setActive failed: %s\n",
                    err ? [[err localizedDescription] UTF8String] : "?");
        }
    }
    s_session_ready = 1;
}

/* ------------------------------------------------------------------------
 * AudioQueue output callback
 * ---------------------------------------------------------------------- */
static void pc_ios_fill_buffer(PCIosAudioDevice* dev, AudioQueueBufferRef buf) {
    UInt32 len = dev->buffer_bytes;
    memset(buf->mAudioData, dev->spec.silence, len);
    if (dev->spec.callback) {
        dev->spec.callback(dev->spec.userdata, (Uint8*)buf->mAudioData, (int)len);
    }
    buf->mAudioDataByteSize = len;
}

static void pc_ios_audio_queue_cb(void* user, AudioQueueRef q, AudioQueueBufferRef buf) {
    PCIosAudioDevice* dev = (PCIosAudioDevice*)user;
    if (dev->closing) return;
    pc_ios_fill_buffer(dev, buf);
    AudioQueueEnqueueBuffer(q, buf, 0, NULL);
}

/* ------------------------------------------------------------------------
 * SDL API
 * ---------------------------------------------------------------------- */
SDL_AudioDeviceID SDL_OpenAudioDevice(const char* device, int iscapture,
                                      const SDL_AudioSpec* desired,
                                      SDL_AudioSpec* obtained,
                                      int allowed_changes) {
    PCIosAudioDevice* dev;
    AudioStreamBasicDescription fmt;
    OSStatus st;
    int i;
    (void)device; (void)allowed_changes;

    if (iscapture) {
        SDL_SetError("Audio capture is not supported");
        return 0;
    }
    if (!desired || desired->freq <= 0 || desired->channels == 0) {
        SDL_SetError("Invalid audio spec");
        return 0;
    }

    pthread_mutex_lock(&s_audio_lock);
    if (s_audio_dev) {
        pthread_mutex_unlock(&s_audio_lock);
        SDL_SetError("Audio device already open");
        return 0;
    }

    pc_ios_audio_session_setup();

    dev = (PCIosAudioDevice*)calloc(1, sizeof(*dev));
    if (!dev) {
        pthread_mutex_unlock(&s_audio_lock);
        SDL_SetError("Out of memory");
        return 0;
    }

    dev->spec = *desired;
    dev->spec.format  = AUDIO_S16SYS;
    dev->spec.silence = 0;
    if (dev->spec.samples == 0) dev->spec.samples = 512;
    dev->spec.size = (Uint32)dev->spec.samples * dev->spec.channels * sizeof(Sint16);
    dev->buffer_bytes = dev->spec.size;

    memset(&fmt, 0, sizeof(fmt));
    fmt.mSampleRate       = (Float64)dev->spec.freq;
    fmt.mFormatID         = kAudioFormatLinearPCM;
    fmt.mFormatFlags      = kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked;
    fmt.mBitsPerChannel   = 16;
    fmt.mChannelsPerFrame = dev->spec.channels;
    fmt.mBytesPerFrame    = fmt.mChannelsPerFrame * 2;
    fmt.mFramesPerPacket  = 1;
    fmt.mBytesPerPacket   = fmt.mBytesPerFrame;

    st = AudioQueueNewOutput(&fmt, pc_ios_audio_queue_cb, dev, NULL, NULL, 0, &dev->queue);
    if (st != noErr) {
        SDL_SetError("AudioQueueNewOutput failed (%d)", (int)st);
        free(dev);
        pthread_mutex_unlock(&s_audio_lock);
        return 0;
    }

    for (i = 0; i < PC_IOS_AUDIO_NUM_BUFFERS; i++) {
        st = AudioQueueAllocateBuffer(dev->queue, dev->buffer_bytes, &dev->buffers[i]);
        if (st != noErr) {
            SDL_SetError("AudioQueueAllocateBuffer failed (%d)", (int)st);
            AudioQueueDispose(dev->queue, true);
            free(dev);
            pthread_mutex_unlock(&s_audio_lock);
            return 0;
        }
    }

    if (obtained) *obtained = dev->spec;
    s_audio_dev = dev;
    pthread_mutex_unlock(&s_audio_lock);
    return PC_IOS_AUDIO_DEVICE_ID;   /* opened paused, like SDL2 */
}

void SDL_PauseAudioDevice(SDL_AudioDeviceID id, int pause_on) {
    PCIosAudioDevice* dev;
    int i;
    if (id != PC_IOS_AUDIO_DEVICE_ID) return;

    pthread_mutex_lock(&s_audio_lock);
    dev = s_audio_dev;
    if (!dev) {
        pthread_mutex_unlock(&s_audio_lock);
        return;
    }
    if (pause_on) {
        if (dev->running) {
            AudioQueuePause(dev->queue);
            dev->running = 0;
        }
    } else if (!dev->running) {
        OSStatus st;
        if (!dev->primed) {
            /* Fill and enqueue all buffers before the first Start. */
            for (i = 0; i < PC_IOS_AUDIO_NUM_BUFFERS; i++) {
                pc_ios_fill_buffer(dev, dev->buffers[i]);
                AudioQueueEnqueueBuffer(dev->queue, dev->buffers[i], 0, NULL);
            }
            dev->primed = 1;
        }
        st = AudioQueueStart(dev->queue, NULL);
        if (st == noErr) {
            dev->running = 1;
        } else {
            SDL_SetError("AudioQueueStart failed (%d)", (int)st);
            fprintf(stderr, "[AUDIO] AudioQueueStart failed (%d)\n", (int)st);
        }
    }
    pthread_mutex_unlock(&s_audio_lock);
}

void SDL_CloseAudioDevice(SDL_AudioDeviceID id) {
    PCIosAudioDevice* dev;
    if (id != PC_IOS_AUDIO_DEVICE_ID) return;

    pthread_mutex_lock(&s_audio_lock);
    dev = s_audio_dev;
    s_audio_dev = NULL;
    pthread_mutex_unlock(&s_audio_lock);
    if (!dev) return;

    dev->closing = 1;
    AudioQueueStop(dev->queue, true);           /* synchronous */
    AudioQueueDispose(dev->queue, true);        /* also frees the buffers */
    free(dev);
}

#endif /* PC_IOS */
