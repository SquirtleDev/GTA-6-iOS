/* Pure helpers for the Squirtle Remote Play chiaki seam: no chiaki, no
 * platform deps, so Tests/harness can unit-test them on Linux.
 * srp_scrub_log / credential logic mirror jni_chiaki.c + PsWake.java
 * from Squirtle Dashboard (the proven LAN stream/wake paths). */
#include "srp_chiaki.h"

#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

static bool contains_ci(const char *hay, const char *needle)
{
	size_t n = strlen(needle);
	for(const char *p = hay; *p; p++)
		if(strncasecmp(p, needle, n) == 0)
			return true;
	return false;
}

static bool is_hex(char c)
{
	return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') ||
	       (c >= 'A' && c <= 'F');
}

void srp_scrub_log(const char *msg, char *out, size_t out_size)
{
	static const char *const bad[] = {
		"regist_key", "rp_key", "rp-key", "morning", "session_key",
		"handshake_key", "encrypted_key", "ecdh", "login pin is",
		"pin:", "pin =", NULL
	};
	if(!out || out_size == 0)
		return;
	out[0] = '\0';
	if(!msg)
		return;
	for(int i = 0; bad[i]; i++) {
		if(contains_ci(msg, bad[i])) {
			snprintf(out, out_size, "[log redacted: key material]");
			return;
		}
	}
	size_t o = 0;
	for(size_t i = 0; msg[i] && o + 1 < out_size; ) {
		if(is_hex(msg[i])) {
			size_t j = i;
			while(is_hex(msg[j]))
				j++;
			if(j - i >= 16) {
				const char *rep = "[hex]";
				size_t r = strlen(rep);
				if(o + r >= out_size)
					break;
				memcpy(out + o, rep, r);
				o += r;
				i = j;
				continue;
			}
		}
		out[o++] = msg[i++];
	}
	out[o] = '\0';
	while(o && (out[o - 1] == '\n' || out[o - 1] == '\r'))
		out[--o] = '\0';
}

uint64_t srp_credential_from_hex(const char *hex)
{
	if(!hex)
		return 0;
	while(*hex && isspace((unsigned char)*hex))
		hex++;
	char buf[17];
	size_t n = 0;
	while(hex[n] && n < 16) {
		if(isspace((unsigned char)hex[n]))
			break;
		if(!is_hex(hex[n]))
			return 0;
		buf[n] = hex[n];
		n++;
	}
	if(n == 0)
		return 0;
	buf[n] = '\0';
	return strtoull(buf, NULL, 16);
}

bool srp_parse_quality(const char *quality, bool ps5, bool hdr,
                       int *width, int *height, int *fps,
                       int *bitrate_kbps, int *codec)
{
	if(!quality || !width || !height || !fps || !bitrate_kbps || !codec)
		return false;
	/* Bitrates follow chiaki's connect_video_profile presets
	 * (1080p60 = 15000 kbps family); Remote Play caps at 1080p60. */
	struct { const char *name; int w, h, fps, kbps; } table[] = {
		{ "1080p60", 1920, 1080, 60, 15000 },
		{ "1080p30", 1920, 1080, 30, 10000 },
		{ "720p60",  1280, 720,  60, 10000 },
		{ "720p30",  1280, 720,  30, 6000 },
		{ "540p60",  960,  540,  60, 6000 },
		{ "540p30",  960,  540,  30, 3000 },
		{ "360p30",  640,  360,  30, 2000 },
	};
	for(size_t i = 0; i < sizeof(table) / sizeof(table[0]); i++) {
		if(strcmp(quality, table[i].name) != 0)
			continue;
		*width = table[i].w;
		*height = table[i].h;
		*fps = table[i].fps;
		*bitrate_kbps = table[i].kbps;
		*codec = !ps5 ? SRP_CODEC_H264
		         : hdr ? SRP_CODEC_H265_HDR : SRP_CODEC_H265;
		return true;
	}
	return false;
}

int srp_nal_type(uint8_t first_byte, int codec)
{
	if(codec == SRP_CODEC_H264)
		return first_byte & 0x1f;
	return (first_byte >> 1) & 0x3f; /* H.265 */
}

bool srp_nal_is_keyframe_slice(int nal_type, int codec)
{
	if(codec == SRP_CODEC_H264)
		return nal_type == 5; /* IDR */
	/* H.265 IRAP: BLA_W_LP..RSV_IRAP_VCL23 = 16..23 (incl. IDR 19/20) */
	return nal_type >= 16 && nal_type <= 23;
}

bool srp_nal_is_parameter_set(int nal_type, int codec)
{
	if(codec == SRP_CODEC_H264)
		return nal_type == 7 || nal_type == 8; /* SPS, PPS */
	return nal_type == 32 || nal_type == 33 || nal_type == 34; /* VPS/SPS/PPS */
}

int srp_annexb_for_each(const uint8_t *buf, size_t len, int codec,
                        void (*cb)(int nal_type, const uint8_t *nal,
                                   size_t nal_len, void *user),
                        void *user)
{
	if(!buf || !cb || len < 4)
		return 0;
	int count = 0;
	size_t i = 0;
	/* Find first start code (00 00 01 or 00 00 00 01). */
	while(i + 3 <= len) {
		if(buf[i] == 0 && buf[i + 1] == 0 && buf[i + 2] == 1)
			break;
		i++;
	}
	while(i + 3 <= len) {
		size_t nal_start = i + 3;
		/* Find next start code; a 4-byte code's extra zero belongs
		 * to the start code, not the previous NAL. */
		size_t j = nal_start;
		size_t next = len;
		while(j + 3 <= len) {
			if(buf[j] == 0 && buf[j + 1] == 0 && buf[j + 2] == 1) {
				next = j;
				break;
			}
			j++;
		}
		size_t nal_end = next;
		/* Trim trailing zero bytes (start-code prefix / padding). */
		while(nal_end > nal_start && buf[nal_end - 1] == 0)
			nal_end--;
		if(nal_end > nal_start) {
			cb(srp_nal_type(buf[nal_start], codec), buf + nal_start,
			   nal_end - nal_start, user);
			count++;
		}
		if(next == len)
			break;
		i = next;
	}
	return count;
}
