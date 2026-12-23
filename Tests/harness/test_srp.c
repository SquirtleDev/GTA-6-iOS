/* Linux harness for the Squirtle Remote Play chiaki seam.
 * Pure helpers + full srp_chiaki.c lifecycle against fake_chiaki.c
 * (real vendored headers). This proves the seam logic, NOT a real
 * PS5 stream: no network, no VideoToolbox, no device. */
#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE 1

#include <stdio.h>
#include <string.h>
#include <unistd.h>

#include "srp_chiaki.h"
#include "fake_chiaki.h"

static int failures, checks;
#define CHECK(cond, name) do { \
	checks++; \
	if(cond) printf("ok   %s\n", name); \
	else { printf("FAIL %s (line %d)\n", name, __LINE__); failures++; } \
} while(0)

/* ---- pure helpers -------------------------------------------------------- */

static void test_scrub(void)
{
	char out[512];
	srp_scrub_log("connected to 192.168.1.50 fine", out, sizeof(out));
	CHECK(strcmp(out, "connected to 192.168.1.50 fine") == 0, "scrub keeps normal line");
	srp_scrub_log("regist_key is abc", out, sizeof(out));
	CHECK(strstr(out, "redacted") != NULL, "scrub drops regist_key line");
	srp_scrub_log("session 0123456789abcdef0123 ok", out, sizeof(out));
	CHECK(strstr(out, "[hex]") != NULL && strstr(out, "0123456789abcdef") == NULL,
	      "scrub redacts long hex run");
	srp_scrub_log("short hex abc123 stays", out, sizeof(out));
	CHECK(strstr(out, "abc123") != NULL, "scrub keeps short hex");
	srp_scrub_log(NULL, out, sizeof(out));
	CHECK(out[0] == '\0', "scrub NULL -> empty");
}

static void test_credential(void)
{
	CHECK(srp_credential_from_hex("aabbccdd") == 0xaabbccddULL, "credential hex");
	CHECK(srp_credential_from_hex("  AABBCCDD ") == 0xaabbccddULL, "credential trim/case");
	CHECK(srp_credential_from_hex("zz") == 0, "credential garbage -> 0");
	CHECK(srp_credential_from_hex(NULL) == 0, "credential NULL -> 0");
	CHECK(srp_credential_from_hex("11223344556677889900") == 0x1122334455667788ULL,
	      "credential truncates to 16 hex chars");
}

static void test_quality(void)
{
	int w, h, fps, kbps, codec;
	CHECK(srp_parse_quality("1080p60", true, true, &w, &h, &fps, &kbps, &codec) &&
	      w == 1920 && h == 1080 && fps == 60 && codec == SRP_CODEC_H265_HDR,
	      "1080p60 PS5 HDR -> H265 HDR");
	CHECK(srp_parse_quality("1080p60", true, false, &w, &h, &fps, &kbps, &codec) &&
	      codec == SRP_CODEC_H265, "1080p60 PS5 -> H265");
	CHECK(srp_parse_quality("720p30", false, true, &w, &h, &fps, &kbps, &codec) &&
	      w == 1280 && codec == SRP_CODEC_H264, "720p30 PS4 -> H264 even if HDR asked");
	CHECK(!srp_parse_quality("4k120", true, true, &w, &h, &fps, &kbps, &codec),
	      "unknown quality rejected");
	CHECK(!srp_parse_quality(NULL, true, true, &w, &h, &fps, &kbps, &codec),
	      "NULL quality rejected");
}

struct nal_collect { int types[16]; size_t lens[16]; int count; };
static void nal_cb(int type, const uint8_t *nal, size_t len, void *user)
{
	struct nal_collect *c = user;
	(void)nal;
	if(c->count < 16) {
		c->types[c->count] = type;
		c->lens[c->count] = len;
		c->count++;
	}
}

static void test_annexb(void)
{
	/* H.264: SPS(7) PPS(8) IDR(5), mixed 3/4-byte start codes */
	uint8_t h264[] = {
		0,0,0,1, 0x67, 0x64,0x00,0x28,
		0,0,1,   0x68, 0xee,0x3c,
		0,0,0,1, 0x65, 0x88,0x84,0x00,0x00
	};
	struct nal_collect c = {0};
	int n = srp_annexb_for_each(h264, sizeof(h264), SRP_CODEC_H264, nal_cb, &c);
	CHECK(n == 3 && c.types[0] == 7 && c.types[1] == 8 && c.types[2] == 5,
	      "annexb h264 SPS/PPS/IDR");
	CHECK(c.lens[2] == 3, "annexb trims trailing zeros");
	CHECK(srp_nal_is_parameter_set(7, SRP_CODEC_H264) &&
	      srp_nal_is_keyframe_slice(5, SRP_CODEC_H264) &&
	      !srp_nal_is_keyframe_slice(1, SRP_CODEC_H264), "h264 nal classification");

	/* H.265: VPS(32) SPS(33) PPS(34) IDR_W_RADL(19) */
	uint8_t h265[] = {
		0,0,0,1, 0x40,0x01, 0x0c,
		0,0,1,   0x42,0x01, 0x01,
		0,0,1,   0x44,0x01, 0xc0,
		0,0,0,1, 0x26,0x01, 0xaf
	};
	memset(&c, 0, sizeof(c));
	n = srp_annexb_for_each(h265, sizeof(h265), SRP_CODEC_H265, nal_cb, &c);
	CHECK(n == 4 && c.types[0] == 32 && c.types[1] == 33 &&
	      c.types[2] == 34 && c.types[3] == 19, "annexb h265 VPS/SPS/PPS/IDR");
	CHECK(srp_nal_is_parameter_set(32, SRP_CODEC_H265) &&
	      srp_nal_is_keyframe_slice(19, SRP_CODEC_H265), "h265 nal classification");

	uint8_t junk[] = { 1, 2, 3 };
	CHECK(srp_annexb_for_each(junk, sizeof(junk), SRP_CODEC_H264, nal_cb, &c) == 0,
	      "annexb junk -> 0");
	CHECK(srp_annexb_for_each(NULL, 0, SRP_CODEC_H264, nal_cb, &c) == 0,
	      "annexb NULL -> 0");
}

/* ---- seam lifecycle against fake chiaki ---------------------------------- */

static int ev_counts[8];
static char last_log[512];
static int video_calls, video_codec_seen;
static bool video_accept = true;
static int audio_header_calls, audio_pcm_bytes, rumble_left, rumble_right;

static void on_event(int type, const char *msg, void *user)
{
	(void)user;
	if(type >= 0 && type < 8)
		ev_counts[type]++;
	if(type == SRP_EV_LOG)
		snprintf(last_log, sizeof(last_log), "%s", msg);
}
static bool on_video(const uint8_t *buf, size_t len, int32_t lost, int codec, void *user)
{
	(void)buf; (void)len; (void)lost; (void)user;
	video_calls++;
	video_codec_seen = codec;
	return video_accept;
}
static void on_audio_header(int ch, int rate, int frame, void *user)
{ (void)ch; (void)rate; (void)frame; (void)user; audio_header_calls++; }
static void on_audio_pcm(const uint8_t *pcm, size_t len, void *user)
{ (void)pcm; (void)user; audio_pcm_bytes += (int)len; }
static void on_rumble(int l, int r, void *user)
{ (void)user; rumble_left = l; rumble_right = r; }

static srp_callbacks test_cb = {
	on_event, on_video, on_audio_header, on_audio_pcm, on_rumble
};

static srp_host found[4];
static int found_count;
static void collect_host(const srp_host *h, void *u)
{
	(void)u;
	if(found_count < 4)
		found[found_count++] = *h;
}

static void test_discovery_and_wake(void)
{
	found_count = 0;
	int n = srp_discover(50, collect_host, NULL);
	(void)n;
	CHECK(found_count == 2, "discovery reports both hosts");
	CHECK(found[0].is_ps5 && strcmp(found[0].addr, "192.168.1.50") == 0 &&
	      found[0].state == 1, "discovery PS5 ready");
	CHECK(!found[1].is_ps5 && found[1].state == 2, "discovery PS4 standby");
	CHECK(srp_discover(0, NULL, NULL) == SRP_ERR_INVALID_ARG, "discovery bad args");

	CHECK(srp_wake("192.168.1.50", srp_credential_from_hex("aabbccdd"), true) == SRP_OK &&
	      fake_wake_credential == 0xaabbccddULL, "wake credential forwarded");
	CHECK(srp_wake("192.168.1.50", 0, true) == SRP_ERR_INVALID_ARG,
	      "wake zero credential rejected");
}

static void test_pair(void)
{
	uint8_t account_id[8] = { 1,2,3,4,5,6,7,8 };
	srp_pair_result out;
	CHECK(srp_pair("192.168.1.50", true, 12345678, NULL, NULL, 1000, &out) ==
	      SRP_ERR_INVALID_ARG, "pair PS5 without account id rejected");
	CHECK(srp_pair("192.168.1.50", true, 12345678, account_id, NULL, 1000, &out) == SRP_OK,
	      "pair succeeds");
	CHECK(fake_regist_pin == 12345678, "pair PIN forwarded");
	CHECK(strcmp(out.regist_key_hex, "aabbccdd") == 0, "pair regist hex");
	CHECK(out.regist_key[0] == 0xaa && out.regist_key[4] == 0 &&
	      out.morning[0] == 0x10 && out.morning[15] == 0x1f, "pair keys copied");
	CHECK(strcmp(out.nickname, "PS5-LivingRoom") == 0, "pair nickname");
	fake_regist_succeed = false;
	CHECK(srp_pair("192.168.1.50", true, 11111111, account_id, NULL, 1000, &out) ==
	      SRP_ERR_PAIR_FAILED, "pair failure reported");
	fake_regist_succeed = true;
}

static void test_session(void)
{
	srp_stream_config cfg;
	memset(&cfg, 0, sizeof(cfg));
	cfg.host = "192.168.1.50";
	cfg.ps5 = true;
	cfg.regist_key[0] = 0xaa;
	for(int i = 0; i < 16; i++)
		cfg.morning[i] = (uint8_t)i;
	srp_parse_quality("1080p60", true, true, &cfg.width, &cfg.height,
	                  &cfg.fps, &cfg.bitrate_kbps, &cfg.codec);

	CHECK(srp_start(NULL, &test_cb, NULL) == SRP_ERR_INVALID_ARG, "start NULL cfg");
	CHECK(srp_start(&cfg, &test_cb, NULL) == SRP_OK, "start ok");
	CHECK(srp_is_running(), "running after start");
	CHECK(fake_last_connect_info.holepunch_session == NULL &&
	      fake_last_connect_info.rudp_sock == NULL, "LAN-only: holepunch/rudp NULL");
	CHECK(fake_last_connect_info.video_profile.codec == SRP_CODEC_H265_HDR &&
	      fake_last_connect_info.enable_dualsense, "connect info profile/dualsense");

	fake_emit_connected();
	CHECK(ev_counts[SRP_EV_CONNECTED] == 1, "connected event");
	fake_emit_log("morning key material here");
	CHECK(strstr(last_log, "redacted") != NULL, "log scrubbed before Swift");
	fake_emit_rumble(200, 90);
	CHECK(rumble_left == 200 && rumble_right == 90, "rumble forwarded");

	/* DualSense haptics = raw S16LE stereo PCM, NOT opus and no
	 * header_cb ever fires. Left full-scale, right silent. */
	{
		uint8_t pcm[30 * 4];
		for(int i = 0; i < 30; i++) {
			int16_t l = (i % 2) ? -32767 : 32767;
			pcm[i*4+0] = (uint8_t)(l & 0xff);
			pcm[i*4+1] = (uint8_t)((l >> 8) & 0xff);
			pcm[i*4+2] = 0; pcm[i*4+3] = 0;
		}
		rumble_left = rumble_right = -1;
		fake_emit_haptics_frame(pcm, sizeof(pcm));
		CHECK(rumble_left > 200 && rumble_right == 0,
		      "haptics raw PCM -> rumble L/R");
		memset(pcm, 0, sizeof(pcm));
		fake_emit_haptics_frame(pcm, sizeof(pcm));
		CHECK(rumble_left == 0 && rumble_right == 0,
		      "haptics silence -> rumble zero");
	}

	uint8_t au[] = { 0,0,0,1, 0x26,0x01, 0xaf };
	video_accept = true;
	CHECK(fake_emit_video(au, sizeof(au), 0) && video_calls == 1 &&
	      video_codec_seen == SRP_CODEC_H265_HDR, "video AU forwarded w/ codec");
	video_accept = false;
	CHECK(!fake_emit_video(au, sizeof(au), 2),
	      "video reject propagates (IDR path)");

	fake_emit_audio_header(2, 48000, 480);
	uint8_t opus_frame[16] = {0};
	fake_emit_audio_frame(opus_frame, sizeof(opus_frame));
	CHECK(audio_header_calls == 1 && audio_pcm_bytes == 32 /* 8 samples/ch * 2 ch * 2 B */,
	      "audio header + PCM forwarded");

	srp_set_controller(SRP_BTN_CROSS | SRP_BTN_R1, 0, 255, 1000, -2000, 32767, -32768);
	CHECK(fake_last_controller.buttons ==
	      (uint32_t)(SRP_BTN_CROSS | SRP_BTN_R1 | (1 << 17)),
	      "controller buttons + R2 analog bit");
	CHECK(fake_last_controller.r2_state == 255 && fake_last_controller.l2_state == 0 &&
	      fake_last_controller.left_x == 1000 && fake_last_controller.left_y == -2000,
	      "controller sticks/triggers");
	srp_set_controller(0, 999, -5, 99999, -99999, 0, 0);
	CHECK(fake_last_controller.l2_state == 255 && fake_last_controller.r2_state == 0 &&
	      fake_last_controller.left_x == 32767 && fake_last_controller.left_y == -32768,
	      "controller values clamped");

	srp_set_controller_touch(0, 0, 0, 0, 0, 0, 0, true, 1000, -1000);
	CHECK(fake_last_controller.touches[0].id == 0 &&
	      fake_last_controller.touches[0].x == 1920 &&
	      fake_last_controller.touches[0].y == 0,
	      "touchpad finger coords mapped 1920x1080");
	srp_set_controller_touch(0, 0, 0, 0, 0, 0, 0, false, 0, 0);
	CHECK(fake_last_controller.touches[0].id == -1,
	      "touchpad finger up");
	srp_set_login_pin("4321");
	CHECK(strcmp(fake_last_login_pin, "4321") == 0, "login pin forwarded");
	CHECK(srp_request_idr() == SRP_OK && fake_idr_count == 1, "IDR request");

	fake_emit_quit();
	CHECK(ev_counts[SRP_EV_QUIT] == 1, "quit event");

	srp_stop();
	usleep(100 * 1000); /* teardown worker */
	CHECK(!srp_is_running() && fake_session_stop_count >= 1 &&
	      fake_session_join_count >= 1 && fake_session_fini_count >= 1,
	      "stop tears down stop+join+fini");
	srp_stop(); /* idempotent */
	usleep(50 * 1000);
	CHECK(!srp_is_running(), "second stop is a no-op");

	/* restart after stop + init failure path */
	CHECK(srp_start(&cfg, &test_cb, NULL) == SRP_OK, "restart after stop");
	srp_stop();
	usleep(100 * 1000);
	fake_fail_session_init = true;
	CHECK(srp_start(&cfg, &test_cb, NULL) == SRP_ERR_CHIAKI && !srp_is_running(),
	      "session_init failure reported, not running");
	fake_fail_session_init = false;
}

int main(void)
{
	test_scrub();
	test_credential();
	test_quality();
	test_annexb();
	test_discovery_and_wake();
	test_pair();
	test_session();
	printf("\n%d checks, %d failures\n", checks, failures);
	return failures ? 1 : 0;
}
