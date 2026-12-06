#ifndef LENTO_CORE_H
#define LENTO_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct LentoVoice LentoVoice;

int32_t lento_worker_main(uint64_t idle_timeout_secs);
int32_t lento_rewrite_worker_main(uint64_t idle_timeout_secs);

LentoVoice *lento_voice_new(void);
void lento_voice_free(LentoVoice *voice);
char *lento_voice_start(
    LentoVoice *voice,
    const char *executable_path,
    const char *model_dir,
    const char *prompt,
    bool live_preview,
    uint64_t max_record_secs,
    const char *output_style
);
void lento_voice_push_pcm(LentoVoice *voice, const float *samples, size_t len);
void lento_voice_stop(LentoVoice *voice);
void lento_voice_cancel(LentoVoice *voice);
void lento_voice_end(LentoVoice *voice);
void lento_voice_shutdown(LentoVoice *voice);
char *lento_voice_snapshot(LentoVoice *voice);

void lento_string_free(char *ptr);

#ifdef __cplusplus
}
#endif

#ifdef __OBJC__
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

BOOL lento_objc_try(void (NS_NOESCAPE ^block)(void), NSError * _Nullable * _Nullable outError);

NS_ASSUME_NONNULL_END
#endif

#endif
