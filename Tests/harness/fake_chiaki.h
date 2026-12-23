/* Test controls for fake_chiaki.c (Linux harness only). */
#ifndef FAKE_CHIAKI_H
#define FAKE_CHIAKI_H
#include <stdbool.h>
#include <stdint.h>
#include <chiaki/session.h>

extern int fake_session_init_count, fake_session_start_count;
extern int fake_session_stop_count, fake_session_join_count;
extern int fake_session_fini_count, fake_idr_count;
extern ChiakiConnectInfo fake_last_connect_info; /* host ptr not owned */
extern ChiakiControllerState fake_last_controller;
extern int fake_controller_count;
extern char fake_last_login_pin[32];
extern int fake_regist_count;
extern uint32_t fake_regist_pin;
extern int fake_wake_count;
extern uint64_t fake_wake_credential;
extern bool fake_fail_session_init;
extern bool fake_regist_succeed;

/* Fire chiaki-side callbacks into the seam, as chiaki threads would. */
void fake_emit_connected(void);
void fake_emit_quit(void);
void fake_emit_rumble(uint8_t left, uint8_t right);
bool fake_emit_video(uint8_t *buf, size_t len, int32_t frames_lost);
void fake_emit_audio_header(uint8_t channels, uint32_t rate, uint32_t frame_size);
void fake_emit_audio_frame(uint8_t *buf, size_t len); /* opus -> PCM x2 */
void fake_emit_log(const char *msg);
void fake_emit_haptics_frame(uint8_t *buf, size_t len); /* raw S16LE stereo PCM */
#endif
