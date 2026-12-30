#include "pjbridge.h"

#include <pjsua-lib/pjsua.h>
#include <pjmedia/tonegen.h>
#include <pjmedia/transport_srtp.h>

#include <ctype.h>
#include <errno.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define PJB_DEFAULT_HOMEBREW_CA "/opt/homebrew/etc/openssl@3/cert.pem"
#define PJB_DEFAULT_SYSTEM_CA   "/etc/ssl/cert.pem"

typedef struct pjb_tonegen_slot_t {
    pj_pool_t *pool;
    pjmedia_port *port;
    pjsua_conf_port_id conf_slot;
} pjb_tonegen_slot_t;

static pthread_mutex_t g_cb_lock = PTHREAD_MUTEX_INITIALIZER;
static pjb_callbacks_t g_callbacks;
static bool g_initialized = false;

static pjsua_transport_id g_udp_tp = PJSUA_INVALID_ID;
static pjsua_transport_id g_tcp_tp = PJSUA_INVALID_ID;
static pjsua_transport_id g_tls_tp = PJSUA_INVALID_ID;
static uint16_t g_bound_udp_port = 0;

static pjsua_acc_id g_main_acc_id = PJSUA_INVALID_ID;
static pjsua_acc_id g_local_acc_id = PJSUA_INVALID_ID;
static int32_t g_main_acc_transport = PJB_TRANSPORT_UDP;

static char g_tls_server_name[256];
static bool g_call_muted[PJSUA_MAX_CALLS];
static pjb_tonegen_slot_t g_tonegens[PJSUA_MAX_CALLS];

static _Thread_local pj_thread_desc tls_thread_desc;
static _Thread_local pj_thread_t *tls_thread_ptr = NULL;

static void ensure_pj_thread(void) {
    if (!g_initialized) {
        return;
    }
    if (!pj_thread_is_registered()) {
        memset(tls_thread_desc, 0, sizeof(tls_thread_desc));
        tls_thread_ptr = NULL;
        pj_thread_register("pjb_worker", tls_thread_desc, &tls_thread_ptr);
    }
}

static void write_err(char *err_buf, size_t err_buf_len, const char *msg) {
    if (!err_buf || err_buf_len == 0) {
        return;
    }
    if (!msg) {
        err_buf[0] = '\0';
        return;
    }
    snprintf(err_buf, err_buf_len, "%s", msg);
}

static void write_pj_err(char *err_buf, size_t err_buf_len, const char *prefix, pj_status_t status) {
    if (!err_buf || err_buf_len == 0) {
        return;
    }
    char pj_msg[256];
    pj_strerror(status, pj_msg, sizeof(pj_msg));
    if (prefix && prefix[0] != '\0') {
        snprintf(err_buf, err_buf_len, "%s: %s (code %d)", prefix, pj_msg, (int)status);
    } else {
        snprintf(err_buf, err_buf_len, "%s (code %d)", pj_msg, (int)status);
    }
}

static void copy_pj_str(const pj_str_t *src, char *dst, size_t dst_len) {
    if (!dst || dst_len == 0) {
        return;
    }
    if (!src || !src->ptr || src->slen <= 0) {
        dst[0] = '\0';
        return;
    }
    size_t n = (size_t)src->slen;
    if (n >= dst_len) {
        n = dst_len - 1;
    }
    memcpy(dst, src->ptr, n);
    dst[n] = '\0';
}

static void parse_remote_info(const pj_str_t *remote_info,
                              char *uri_out, size_t uri_len,
                              char *display_out, size_t display_len) {
    char raw[512];
    copy_pj_str(remote_info, raw, sizeof(raw));

    if (uri_out && uri_len > 0) {
        uri_out[0] = '\0';
    }
    if (display_out && display_len > 0) {
        display_out[0] = '\0';
    }

    char *lt = strchr(raw, '<');
    char *gt = lt ? strchr(lt + 1, '>') : NULL;
    if (lt && gt && gt > lt) {
        size_t ulen = (size_t)(gt - (lt + 1));
        if (uri_out && uri_len > 0) {
            if (ulen >= uri_len) ulen = uri_len - 1;
            memcpy(uri_out, lt + 1, ulen);
            uri_out[ulen] = '\0';
        }
        /* Extract display name before '<' */
        char *start = raw;
        char *end = lt;
        while (start < end && isspace((unsigned char)*start)) start++;
        while (end > start && isspace((unsigned char)*(end - 1))) end--;
        if (end - start >= 2 && *start == '"' && *(end - 1) == '"') {
            start++;
            end--;
        }
        size_t dlen = (size_t)(end - start);
        if (display_out && display_len > 0) {
            if (dlen >= display_len) dlen = display_len - 1;
            memcpy(display_out, start, dlen);
            display_out[dlen] = '\0';
        }
    } else {
        if (uri_out && uri_len > 0) {
            snprintf(uri_out, uri_len, "%s", raw);
        }
    }
}

static pjb_callbacks_t snapshot_callbacks(void) {
    pjb_callbacks_t cb;
    pthread_mutex_lock(&g_cb_lock);
    cb = g_callbacks;
    pthread_mutex_unlock(&g_cb_lock);
    return cb;
}

static bool query_call_media_details(pjsua_call_id call_id,
                                     bool *out_is_srtp,
                                     char *codec_out,
                                     size_t codec_len,
                                     int32_t *out_clock_rate,
                                     char *remote_rtp_out,
                                     size_t remote_rtp_len) {
    if (out_is_srtp) *out_is_srtp = false;
    if (codec_out && codec_len > 0) codec_out[0] = '\0';
    if (out_clock_rate) *out_clock_rate = 0;
    if (remote_rtp_out && remote_rtp_len > 0) remote_rtp_out[0] = '\0';

    pjsua_call_info ci;
    if (pjsua_call_get_info(call_id, &ci) != PJ_SUCCESS) {
        return false;
    }

    int audio_med_idx = -1;
    for (unsigned i = 0; i < ci.media_cnt; ++i) {
        if (ci.media[i].type == PJMEDIA_TYPE_AUDIO &&
            (ci.media[i].status == PJSUA_CALL_MEDIA_ACTIVE ||
             ci.media[i].status == PJSUA_CALL_MEDIA_REMOTE_HOLD ||
             ci.media[i].status == PJSUA_CALL_MEDIA_LOCAL_HOLD)) {
            audio_med_idx = (int)i;
            break;
        }
    }
    if (audio_med_idx < 0) {
        return false;
    }

    pjsua_stream_info si;
    if (pjsua_call_get_stream_info(call_id, (unsigned)audio_med_idx, &si) == PJ_SUCCESS &&
        si.type == PJMEDIA_TYPE_AUDIO) {
        if (codec_out && codec_len > 0) {
            char enc[48];
            copy_pj_str(&si.info.aud.fmt.encoding_name, enc, sizeof(enc));
            if (enc[0] != '\0') {
                snprintf(codec_out, codec_len, "%s/%u", enc, si.info.aud.fmt.clock_rate);
            }
        }
        if (out_clock_rate) {
            *out_clock_rate = (int32_t)si.info.aud.fmt.clock_rate;
        }
        if (remote_rtp_out && remote_rtp_len > 0) {
            if (pj_sockaddr_has_addr(&si.info.aud.rem_addr)) {
                pj_sockaddr_print(&si.info.aud.rem_addr, remote_rtp_out, (int)remote_rtp_len, 3);
            }
        }
    }

    pjmedia_transport_info tp_info;
    pjmedia_transport_info_init(&tp_info);
    if (pjsua_call_get_med_transport_info(call_id, (unsigned)audio_med_idx, &tp_info) == PJ_SUCCESS) {
        for (unsigned j = 0; j < tp_info.specific_info_cnt; ++j) {
            if (tp_info.spc_info[j].type == PJMEDIA_TRANSPORT_TYPE_SRTP) {
                const pjmedia_srtp_info *srtp_info =
                    (const pjmedia_srtp_info *)tp_info.spc_info[j].buffer;
                if (srtp_info && srtp_info->active) {
                    if (out_is_srtp) *out_is_srtp = true;
                }
                break;
            }
        }
    }

    return true;
}

static void cleanup_tonegen_for_call(int32_t call_id) {
    if (call_id < 0 || call_id >= PJSUA_MAX_CALLS) {
        return;
    }
    pjb_tonegen_slot_t *tg = &g_tonegens[call_id];
    if (tg->conf_slot != PJSUA_INVALID_ID) {
        pjsua_conf_remove_port(tg->conf_slot);
        tg->conf_slot = PJSUA_INVALID_ID;
    }
    if (tg->port) {
        pjmedia_port_destroy(tg->port);
        tg->port = NULL;
    }
    if (tg->pool) {
        pj_pool_release(tg->pool);
        tg->pool = NULL;
    }
}

static void cleanup_all_tonegens(void) {
    for (int i = 0; i < PJSUA_MAX_CALLS; ++i) {
        cleanup_tonegen_for_call(i);
    }
}

/* ==================== PJSUA Callbacks ==================== */

static void on_log_cb(int level, const char *data, int len) {
    pjb_callbacks_t cb = snapshot_callbacks();
    if (!cb.on_log || !data || len <= 0) {
        return;
    }
    char stack_buf[4096];
    char *msg = stack_buf;
    if ((size_t)len >= sizeof(stack_buf)) {
        msg = (char *)malloc((size_t)len + 1);
        if (!msg) {
            return;
        }
    }
    memcpy(msg, data, (size_t)len);
    msg[len] = '\0';
    cb.on_log((int32_t)level, msg, cb.user_data);
    if (msg != stack_buf) {
        free(msg);
    }
}

static void on_reg_state2_cb(pjsua_acc_id acc_id, pjsua_reg_info *info) {
    if (acc_id != g_main_acc_id) {
        return;
    }
    pjb_callbacks_t cb = snapshot_callbacks();
    if (!cb.on_reg_state) {
        return;
    }
    pjsua_acc_info ai;
    if (pjsua_acc_get_info(acc_id, &ai) != PJ_SUCCESS) {
        return;
    }
    char reason[256];
    reason[0] = '\0';
    if (info && info->cbparam && info->cbparam->reason.slen > 0) {
        copy_pj_str(&info->cbparam->reason, reason, sizeof(reason));
    } else {
        copy_pj_str(&ai.status_text, reason, sizeof(reason));
    }
    bool is_active = (ai.status >= 200 && ai.status < 300 && ai.expires > 0);
    cb.on_reg_state((int32_t)acc_id, is_active, (int32_t)ai.status, reason, g_main_acc_transport, cb.user_data);
}

static void on_incoming_call_cb(pjsua_acc_id acc_id, pjsua_call_id call_id, pjsip_rx_data *rdata) {
    PJ_UNUSED_ARG(rdata);
    if (call_id >= 0 && call_id < PJSUA_MAX_CALLS) {
        g_call_muted[call_id] = false;
    }

    pjsua_call_info ci;
    if (pjsua_call_get_info(call_id, &ci) != PJ_SUCCESS) {
        return;
    }

    /* Send 180 Ringing so remote party hears ringback while user decides */
    pjsua_call_answer(call_id, 180, NULL, NULL);

    char remote_uri[512];
    char display_name[256];
    parse_remote_info(&ci.remote_info, remote_uri, sizeof(remote_uri), display_name, sizeof(display_name));

    bool is_local = (acc_id == g_local_acc_id);
    pjb_callbacks_t cb = snapshot_callbacks();
    if (cb.on_incoming_call) {
        cb.on_incoming_call((int32_t)call_id, remote_uri, display_name, is_local, cb.user_data);
    }
}

static int32_t map_inv_state(pjsip_inv_state state) {
    switch (state) {
        case PJSIP_INV_STATE_CALLING:      return PJB_CALL_STATE_CALLING;
        case PJSIP_INV_STATE_INCOMING:     return PJB_CALL_STATE_INCOMING;
        case PJSIP_INV_STATE_EARLY:        return PJB_CALL_STATE_EARLY;
        case PJSIP_INV_STATE_CONNECTING:   return PJB_CALL_STATE_CONNECTING;
        case PJSIP_INV_STATE_CONFIRMED:    return PJB_CALL_STATE_CONFIRMED;
        case PJSIP_INV_STATE_DISCONNECTED: return PJB_CALL_STATE_DISCONNECTED;
        default:                           return PJB_CALL_STATE_NULL;
    }
}

static void on_call_state_cb(pjsua_call_id call_id, pjsip_event *e) {
    PJ_UNUSED_ARG(e);
    pjsua_call_info ci;
    if (pjsua_call_get_info(call_id, &ci) != PJ_SUCCESS) {
        return;
    }

    int32_t mapped = map_inv_state(ci.state);
    if (ci.state == PJSIP_INV_STATE_DISCONNECTED) {
        if (call_id >= 0 && call_id < PJSUA_MAX_CALLS) {
            g_call_muted[call_id] = false;
            cleanup_tonegen_for_call((int32_t)call_id);
        }
    }

    if (mapped == PJB_CALL_STATE_NULL) {
        return;
    }

    char status_text[256];
    char remote_uri[512];
    char display_name[256];
    copy_pj_str(&ci.last_status_text, status_text, sizeof(status_text));
    parse_remote_info(&ci.remote_info, remote_uri, sizeof(remote_uri), display_name, sizeof(display_name));

    pjb_callbacks_t cb = snapshot_callbacks();
    if (cb.on_call_state) {
        cb.on_call_state((int32_t)call_id,
                         mapped,
                         (int32_t)ci.last_status,
                         status_text,
                         remote_uri,
                         display_name,
                         cb.user_data);
    }
}

static void on_call_media_state_cb(pjsua_call_id call_id) {
    pjsua_call_info ci;
    if (pjsua_call_get_info(call_id, &ci) != PJ_SUCCESS) {
        return;
    }

    bool is_active = false;
    bool is_on_hold = false;

    for (unsigned i = 0; i < ci.media_cnt; ++i) {
        if (ci.media[i].type != PJMEDIA_TYPE_AUDIO) {
            continue;
        }
        pjsua_call_media_status st = ci.media[i].status;
        if (st == PJSUA_CALL_MEDIA_ACTIVE || st == PJSUA_CALL_MEDIA_REMOTE_HOLD) {
            pjsua_conf_port_id slot = ci.media[i].stream.aud.conf_slot;
            if (slot != PJSUA_INVALID_ID) {
                pjsua_conf_connect(slot, 0);
                bool muted = (call_id >= 0 && call_id < PJSUA_MAX_CALLS) ? g_call_muted[call_id] : false;
                if (!muted) {
                    pjsua_conf_connect(0, slot);
                } else {
                    pjsua_conf_disconnect(0, slot);
                }
            }
            if (st == PJSUA_CALL_MEDIA_ACTIVE) {
                is_active = true;
            } else {
                is_on_hold = true;
            }
        } else if (st == PJSUA_CALL_MEDIA_LOCAL_HOLD) {
            is_on_hold = true;
        }
    }

    bool is_srtp = false;
    char codec_name[64];
    query_call_media_details(call_id, &is_srtp, codec_name, sizeof(codec_name), NULL, NULL, 0);

    pjb_callbacks_t cb = snapshot_callbacks();
    if (cb.on_call_media_state) {
        cb.on_call_media_state((int32_t)call_id, is_active, is_on_hold, is_srtp, codec_name, cb.user_data);
    }
}

static void on_call_transfer_status_cb(pjsua_call_id call_id,
                                       int st_code,
                                       const pj_str_t *st_text,
                                       pj_bool_t final,
                                       pj_bool_t *p_cont) {
    PJ_UNUSED_ARG(p_cont);
    char text[256];
    copy_pj_str(st_text, text, sizeof(text));
    pjb_callbacks_t cb = snapshot_callbacks();
    if (cb.on_transfer_status) {
        cb.on_transfer_status((int32_t)call_id, (int32_t)st_code, text, final != PJ_FALSE, cb.user_data);
    }
}

/* ==================== Helpers ==================== */

static unsigned parse_csv_tokens(const char *input, char storage[][128], pj_str_t *out_arr, unsigned max_cnt) {
    if (!input || input[0] == '\0' || max_cnt == 0) {
        return 0;
    }
    unsigned cnt = 0;
    const char *p = input;
    while (*p != '\0' && cnt < max_cnt) {
        while (*p != '\0' && (*p == ',' || *p == ';' || isspace((unsigned char)*p))) {
            p++;
        }
        if (*p == '\0') {
            break;
        }
        const char *start = p;
        while (*p != '\0' && *p != ',' && *p != ';' && !isspace((unsigned char)*p)) {
            p++;
        }
        size_t len = (size_t)(p - start);
        if (len > 0) {
            if (len >= 128) len = 127;
            memcpy(storage[cnt], start, len);
            storage[cnt][len] = '\0';
            out_arr[cnt] = pj_str(storage[cnt]);
            cnt++;
        }
    }
    return cnt;
}

static bool has_prefix_ci(const char *str, const char *prefix) {
    while (*prefix) {
        if (*str == '\0' || tolower((unsigned char)*str) != tolower((unsigned char)*prefix)) {
            return false;
        }
        str++;
        prefix++;
    }
    return true;
}

static bool contains_ci(const char *haystack, const char *needle) {
    if (!haystack || !needle || *needle == '\0') {
        return false;
    }
    size_t nlen = strlen(needle);
    for (const char *p = haystack; *p != '\0'; ++p) {
        if (strncasecmp(p, needle, nlen) == 0) {
            return true;
        }
    }
    return false;
}

/* ==================== Public C API ==================== */

int32_t pjb_init(const pjb_init_config_t *config,
                 const pjb_callbacks_t *callbacks,
                 char *err_buf,
                 size_t err_buf_len) {
    if (g_initialized) {
        pjb_destroy();
    }

    for (int i = 0; i < PJSUA_MAX_CALLS; ++i) {
        g_call_muted[i] = false;
        g_tonegens[i].pool = NULL;
        g_tonegens[i].port = NULL;
        g_tonegens[i].conf_slot = PJSUA_INVALID_ID;
    }
    g_tls_server_name[0] = '\0';

    pthread_mutex_lock(&g_cb_lock);
    if (callbacks) {
        g_callbacks = *callbacks;
    } else {
        memset(&g_callbacks, 0, sizeof(g_callbacks));
    }
    pthread_mutex_unlock(&g_cb_lock);

    pj_status_t status = pjsua_create();
    if (status != PJ_SUCCESS) {
        write_pj_err(err_buf, err_buf_len, "pjsua_create failed", status);
        return PJB_ERR_GENERAL;
    }

    pjsua_config ua_cfg;
    pjsua_logging_config log_cfg;
    pjsua_media_config media_cfg;

    pjsua_config_default(&ua_cfg);
    pjsua_logging_config_default(&log_cfg);
    pjsua_media_config_default(&media_cfg);

    ua_cfg.max_calls = PJSUA_MAX_CALLS;
    ua_cfg.srtp_secure_signaling = 0;
    ua_cfg.cb.on_incoming_call = &on_incoming_call_cb;
    ua_cfg.cb.on_call_state = &on_call_state_cb;
    ua_cfg.cb.on_call_media_state = &on_call_media_state_cb;
    ua_cfg.cb.on_reg_state2 = &on_reg_state2_cb;
    ua_cfg.cb.on_call_transfer_status = &on_call_transfer_status_cb;

    char ua_buf[256];
    if (config && config->user_agent && config->user_agent[0] != '\0') {
        snprintf(ua_buf, sizeof(ua_buf), "%s", config->user_agent);
        ua_cfg.user_agent = pj_str(ua_buf);
    }

    char stun_storage[8][128];
    if (config && config->stun_servers && config->stun_servers[0] != '\0') {
        unsigned max_stun = PJ_ARRAY_SIZE(ua_cfg.stun_srv);
        if (max_stun > 8) max_stun = 8;
        ua_cfg.stun_srv_cnt = parse_csv_tokens(config->stun_servers, stun_storage, ua_cfg.stun_srv, max_stun);
    }

    char dns_storage[4][128];
    if (config && config->dns_srv_servers && config->dns_srv_servers[0] != '\0') {
        unsigned max_dns = PJ_ARRAY_SIZE(ua_cfg.nameserver);
        if (max_dns > 4) max_dns = 4;
        ua_cfg.nameserver_count = parse_csv_tokens(config->dns_srv_servers, dns_storage, ua_cfg.nameserver, max_dns);
    }

    log_cfg.level = 4;
    log_cfg.console_level = 4;
    log_cfg.msg_logging = PJ_TRUE;
    log_cfg.cb = &on_log_cb;

    media_cfg.snd_auto_close_time = 1;
    media_cfg.no_vad = (config && config->vad_enabled) ? PJ_FALSE : PJ_TRUE;
    media_cfg.ec_tail_len = (config && !config->echo_cancellation) ? 0 : 20;

    status = pjsua_init(&ua_cfg, &log_cfg, &media_cfg);
    if (status != PJ_SUCCESS) {
        write_pj_err(err_buf, err_buf_len, "pjsua_init failed", status);
        pjsua_destroy();
        return PJB_ERR_GENERAL;
    }

    /* Create IPv4 UDP transport */
    pjsua_transport_config udp_cfg;
    pjsua_transport_config_default(&udp_cfg);
    udp_cfg.port = config ? config->local_port : 0;

    status = pjsua_transport_create(PJSIP_TRANSPORT_UDP, &udp_cfg, &g_udp_tp);
    if (status != PJ_SUCCESS && udp_cfg.port != 0) {
        /* Fallback to ephemeral port if requested port is busy */
        udp_cfg.port = 0;
        status = pjsua_transport_create(PJSIP_TRANSPORT_UDP, &udp_cfg, &g_udp_tp);
    }
    if (status != PJ_SUCCESS) {
        write_pj_err(err_buf, err_buf_len, "UDP transport creation failed", status);
        pjsua_destroy();
        return PJB_ERR_GENERAL;
    }

    pjsua_transport_info tp_info;
    if (pjsua_transport_get_info(g_udp_tp, &tp_info) == PJ_SUCCESS) {
        uint16_t port = (uint16_t)pj_sockaddr_get_port(&tp_info.local_addr);
        if (port == 0 && tp_info.local_name.port > 0) {
            port = (uint16_t)tp_info.local_name.port;
        }
        g_bound_udp_port = port;
    } else {
        g_bound_udp_port = 0;
    }

    /* Create IPv4 TCP transport */
    pjsua_transport_config tcp_cfg;
    pjsua_transport_config_default(&tcp_cfg);
    tcp_cfg.port = config ? config->local_port : 0;
    status = pjsua_transport_create(PJSIP_TRANSPORT_TCP, &tcp_cfg, &g_tcp_tp);
    if (status != PJ_SUCCESS && tcp_cfg.port != 0) {
        tcp_cfg.port = 0;
        status = pjsua_transport_create(PJSIP_TRANSPORT_TCP, &tcp_cfg, &g_tcp_tp);
    }
    if (status != PJ_SUCCESS) {
        g_tcp_tp = PJSUA_INVALID_ID;
    }

    status = pjsua_start();
    if (status != PJ_SUCCESS) {
        write_pj_err(err_buf, err_buf_len, "pjsua_start failed", status);
        pjsua_destroy();
        g_udp_tp = PJSUA_INVALID_ID;
        g_tcp_tp = PJSUA_INVALID_ID;
        g_bound_udp_port = 0;
        return PJB_ERR_GENERAL;
    }

    /* Keep sound device closed while idle (AirPods / Bluetooth HFP protection) */
    pjsua_set_null_snd_dev();

    g_initialized = true;
    return PJB_OK;
}

void pjb_destroy(void) {
    if (!g_initialized) {
        return;
    }
    ensure_pj_thread();

    pthread_mutex_lock(&g_cb_lock);
    memset(&g_callbacks, 0, sizeof(g_callbacks));
    pthread_mutex_unlock(&g_cb_lock);

    cleanup_all_tonegens();
    pjsua_call_hangup_all();
    pjsua_destroy();

    g_initialized = false;
    g_udp_tp = PJSUA_INVALID_ID;
    g_tcp_tp = PJSUA_INVALID_ID;
    g_tls_tp = PJSUA_INVALID_ID;
    g_main_acc_id = PJSUA_INVALID_ID;
    g_local_acc_id = PJSUA_INVALID_ID;
    g_bound_udp_port = 0;
    g_main_acc_transport = PJB_TRANSPORT_UDP;
    g_tls_server_name[0] = '\0';
}

uint16_t pjb_get_bound_udp_port(void) {
    return g_bound_udp_port;
}

int32_t pjb_handle_ip_change(char *err_buf, size_t err_buf_len) {
    if (!g_initialized) {
        write_err(err_buf, err_buf_len, "SIP engine is not initialized");
        return PJB_ERR_NOT_INITIALIZED;
    }
    ensure_pj_thread();

    pjsua_ip_change_param param;
    pjsua_ip_change_param_default(&param);
    pj_status_t status = pjsua_handle_ip_change(&param);
    if (status != PJ_SUCCESS) {
        write_pj_err(err_buf, err_buf_len, "pjsua_handle_ip_change failed", status);
        return PJB_ERR_GENERAL;
    }
    return PJB_OK;
}

int32_t pjb_tls_configure(const pjb_tls_config_t *tls_cfg,
                          char *err_buf,
                          size_t err_buf_len) {
    if (!g_initialized) {
        write_err(err_buf, err_buf_len, "SIP engine is not initialized");
        return PJB_ERR_NOT_INITIALIZED;
    }
    if (!tls_cfg) {
        write_err(err_buf, err_buf_len, "TLS configuration is null");
        return PJB_ERR_TLS_TRANSPORT;
    }
    ensure_pj_thread();

    /* Validate all provided file paths BEFORE calling PJSIP */
    if (tls_cfg->ca_list_file && tls_cfg->ca_list_file[0] != '\0') {
        if (access(tls_cfg->ca_list_file, R_OK) != 0) {
            char msg[512];
            snprintf(msg, sizeof(msg), "CA certificate file is missing or unreadable: %s", tls_cfg->ca_list_file);
            write_err(err_buf, err_buf_len, msg);
            return PJB_ERR_INVALID_TLS_FILE;
        }
    }
    if (tls_cfg->cert_file && tls_cfg->cert_file[0] != '\0') {
        if (access(tls_cfg->cert_file, R_OK) != 0) {
            char msg[512];
            snprintf(msg, sizeof(msg), "Client certificate file is missing or unreadable: %s", tls_cfg->cert_file);
            write_err(err_buf, err_buf_len, msg);
            return PJB_ERR_INVALID_TLS_FILE;
        }
    }
    if (tls_cfg->privkey_file && tls_cfg->privkey_file[0] != '\0') {
        if (access(tls_cfg->privkey_file, R_OK) != 0) {
            char msg[512];
            snprintf(msg, sizeof(msg), "Private key file is missing or unreadable: %s", tls_cfg->privkey_file);
            write_err(err_buf, err_buf_len, msg);
            return PJB_ERR_INVALID_TLS_FILE;
        }
    }

    char effective_ca[1024];
    effective_ca[0] = '\0';
    if (tls_cfg->ca_list_file && tls_cfg->ca_list_file[0] != '\0') {
        snprintf(effective_ca, sizeof(effective_ca), "%s", tls_cfg->ca_list_file);
    } else if (tls_cfg->verify_server) {
        if (access(PJB_DEFAULT_HOMEBREW_CA, R_OK) == 0) {
            snprintf(effective_ca, sizeof(effective_ca), "%s", PJB_DEFAULT_HOMEBREW_CA);
        } else if (access(PJB_DEFAULT_SYSTEM_CA, R_OK) == 0) {
            snprintf(effective_ca, sizeof(effective_ca), "%s", PJB_DEFAULT_SYSTEM_CA);
        } else {
            write_err(err_buf, err_buf_len,
                      "Server certificate verification enabled but no default CA bundle found (/opt/homebrew/etc/openssl@3/cert.pem or /etc/ssl/cert.pem)");
            return PJB_ERR_INVALID_TLS_FILE;
        }
    }

    /* Close previous TLS transport cleanly before creating a new one */
    if (g_tls_tp != PJSUA_INVALID_ID) {
        pjsua_transport_close(g_tls_tp, PJ_FALSE);
        g_tls_tp = PJSUA_INVALID_ID;
    }

    pjsua_transport_config tp_cfg;
    pjsua_transport_config_default(&tp_cfg);
    tp_cfg.port = 0;

    tp_cfg.tls_setting.verify_server = tls_cfg->verify_server ? PJ_TRUE : PJ_FALSE;
    tp_cfg.tls_setting.verify_client = tls_cfg->verify_client ? PJ_TRUE : PJ_FALSE;

    char cert_buf[1024];
    char key_buf[1024];
    char pass_buf[512];
    cert_buf[0] = '\0';
    key_buf[0] = '\0';
    pass_buf[0] = '\0';

    if (effective_ca[0] != '\0') {
        tp_cfg.tls_setting.ca_list_file = pj_str(effective_ca);
    }
    if (tls_cfg->cert_file && tls_cfg->cert_file[0] != '\0') {
        snprintf(cert_buf, sizeof(cert_buf), "%s", tls_cfg->cert_file);
        tp_cfg.tls_setting.cert_file = pj_str(cert_buf);
    }
    if (tls_cfg->privkey_file && tls_cfg->privkey_file[0] != '\0') {
        snprintf(key_buf, sizeof(key_buf), "%s", tls_cfg->privkey_file);
        tp_cfg.tls_setting.privkey_file = pj_str(key_buf);
    }
    if (tls_cfg->password && tls_cfg->password[0] != '\0') {
        snprintf(pass_buf, sizeof(pass_buf), "%s", tls_cfg->password);
        tp_cfg.tls_setting.password = pj_str(pass_buf);
    }

    switch (tls_cfg->method) {
        case PJB_TLS_METHOD_TLS12:
            tp_cfg.tls_setting.method = PJSIP_TLSV1_2_METHOD;
            tp_cfg.tls_setting.proto = PJ_SSL_SOCK_PROTO_TLS1_2;
            break;
        case PJB_TLS_METHOD_TLS13:
            tp_cfg.tls_setting.method = PJSIP_TLSV1_3_METHOD;
            tp_cfg.tls_setting.proto = PJ_SSL_SOCK_PROTO_TLS1_3;
            break;
        case PJB_TLS_METHOD_AUTO:
        default:
            tp_cfg.tls_setting.method = PJSIP_SSL_UNSPECIFIED_METHOD;
            tp_cfg.tls_setting.proto = PJ_SSL_SOCK_PROTO_TLS1_2 | PJ_SSL_SOCK_PROTO_TLS1_3;
            break;
    }

    if (tls_cfg->server_name && tls_cfg->server_name[0] != '\0') {
        snprintf(g_tls_server_name, sizeof(g_tls_server_name), "%s", tls_cfg->server_name);
    } else {
        g_tls_server_name[0] = '\0';
    }

    pj_status_t status = pjsua_transport_create(PJSIP_TRANSPORT_TLS, &tp_cfg, &g_tls_tp);
    if (status != PJ_SUCCESS) {
        g_tls_tp = PJSUA_INVALID_ID;
        write_pj_err(err_buf, err_buf_len, "TLS transport creation failed", status);
        return PJB_ERR_TLS_TRANSPORT;
    }

    return PJB_OK;
}

void pjb_account_remove(void) {
    if (!g_initialized) {
        return;
    }
    ensure_pj_thread();
    if (g_main_acc_id != PJSUA_INVALID_ID) {
        pjsua_acc_del(g_main_acc_id);
        g_main_acc_id = PJSUA_INVALID_ID;
    }
}

int32_t pjb_account_set(const pjb_account_config_t *acc_cfg,
                        char *err_buf,
                        size_t err_buf_len) {
    if (!g_initialized) {
        write_err(err_buf, err_buf_len, "SIP engine is not initialized");
        return PJB_ERR_NOT_INITIALIZED;
    }
    if (!acc_cfg) {
        write_err(err_buf, err_buf_len, "Account configuration is null");
        return PJB_ERR_ACCOUNT;
    }
    ensure_pj_thread();

    if (g_main_acc_id != PJSUA_INVALID_ID) {
        pjsua_acc_del(g_main_acc_id);
        g_main_acc_id = PJSUA_INVALID_ID;
    }

    const char *domain = (acc_cfg->domain && acc_cfg->domain[0] != '\0')
        ? acc_cfg->domain
        : (acc_cfg->server ? acc_cfg->server : "");
    const char *server = (acc_cfg->server && acc_cfg->server[0] != '\0')
        ? acc_cfg->server
        : domain;
    const char *username = acc_cfg->username ? acc_cfg->username : "";
    const char *auth_id = (acc_cfg->auth_id && acc_cfg->auth_id[0] != '\0')
        ? acc_cfg->auth_id
        : username;
    const char *password = acc_cfg->password ? acc_cfg->password : "";

    if (domain[0] == '\0' || username[0] == '\0') {
        write_err(err_buf, err_buf_len, "Account username and server/domain are required");
        return PJB_ERR_ACCOUNT;
    }

    const char *transport_param = "";
    if (acc_cfg->transport == PJB_TRANSPORT_TCP) {
        transport_param = ";transport=tcp";
    } else if (acc_cfg->transport == PJB_TRANSPORT_TLS) {
        transport_param = ";transport=tls";
    }

    char id_buf[512];
    if (acc_cfg->display_name && acc_cfg->display_name[0] != '\0') {
        char safe_display[200];
        size_t j = 0;
        for (size_t i = 0; acc_cfg->display_name[i] != '\0' && j + 1 < sizeof(safe_display); ++i) {
            if (acc_cfg->display_name[i] != '"' && acc_cfg->display_name[i] != '\\') {
                safe_display[j++] = acc_cfg->display_name[i];
            }
        }
        safe_display[j] = '\0';
        snprintf(id_buf, sizeof(id_buf), "\"%s\" <sip:%s@%s>", safe_display, username, domain);
    } else {
        snprintf(id_buf, sizeof(id_buf), "sip:%s@%s", username, domain);
    }

    char reg_buf[512];
    if (has_prefix_ci(server, "sip:") || has_prefix_ci(server, "sips:")) {
        if (contains_ci(server, "transport=")) {
            snprintf(reg_buf, sizeof(reg_buf), "%s", server);
        } else {
            snprintf(reg_buf, sizeof(reg_buf), "%s%s", server, transport_param);
        }
    } else {
        snprintf(reg_buf, sizeof(reg_buf), "sip:%s%s", server, transport_param);
    }

    char proxy_buf[512];
    proxy_buf[0] = '\0';
    if (acc_cfg->outbound_proxy && acc_cfg->outbound_proxy[0] != '\0') {
        const char *op = acc_cfg->outbound_proxy;
        bool has_scheme = has_prefix_ci(op, "sip:") || has_prefix_ci(op, "sips:");
        bool has_tp = contains_ci(op, "transport=");
        bool has_lr = contains_ci(op, ";lr");
        snprintf(proxy_buf, sizeof(proxy_buf), "%s%s%s%s",
                 has_scheme ? "" : "sip:",
                 op,
                 has_tp ? "" : transport_param,
                 has_lr ? "" : ";lr");
    }

    char auth_buf[256];
    char pass_buf[256];
    snprintf(auth_buf, sizeof(auth_buf), "%s", auth_id);
    snprintf(pass_buf, sizeof(pass_buf), "%s", password);

    pjsua_acc_config cfg;
    pjsua_acc_config_default(&cfg);

    cfg.id = pj_str(id_buf);
    cfg.reg_uri = pj_str(reg_buf);
    cfg.cred_count = 1;
    cfg.cred_info[0].realm = pj_str("*");
    cfg.cred_info[0].scheme = pj_str("digest");
    cfg.cred_info[0].username = pj_str(auth_buf);
    cfg.cred_info[0].data_type = PJSIP_CRED_DATA_PLAIN_PASSWD;
    cfg.cred_info[0].data = pj_str(pass_buf);

    if (proxy_buf[0] != '\0') {
        cfg.proxy_cnt = 1;
        cfg.proxy[0] = pj_str(proxy_buf);
    }

    if (acc_cfg->transport == PJB_TRANSPORT_TLS) {
        if (g_tls_tp == PJSUA_INVALID_ID) {
            write_err(err_buf, err_buf_len, "TLS transport is not configured");
            return PJB_ERR_TLS_TRANSPORT;
        }
        cfg.transport_id = g_tls_tp;
    } else if (acc_cfg->transport == PJB_TRANSPORT_TCP && g_tcp_tp != PJSUA_INVALID_ID) {
        cfg.transport_id = g_tcp_tp;
    } else if (g_udp_tp != PJSUA_INVALID_ID) {
        cfg.transport_id = g_udp_tp;
    }

    /* SRTP configuration */
    cfg.srtp_secure_signaling = 0;
    pjsua_srtp_opt_default(&cfg.srtp_opt);
    switch (acc_cfg->srtp_mode) {
        case PJB_SRTP_OPTIONAL:
            cfg.use_srtp = PJMEDIA_SRTP_OPTIONAL;
            break;
        case PJB_SRTP_MANDATORY:
            cfg.use_srtp = PJMEDIA_SRTP_MANDATORY;
            break;
        case PJB_SRTP_DTLS:
            cfg.use_srtp = PJMEDIA_SRTP_MANDATORY;
            cfg.srtp_opt.keying_count = 1;
            cfg.srtp_opt.keying[0] = PJMEDIA_SRTP_KEYING_DTLS_SRTP;
            break;
        case PJB_SRTP_DTLS_SDES:
            cfg.use_srtp = PJMEDIA_SRTP_MANDATORY;
            cfg.srtp_opt.keying_count = 2;
            cfg.srtp_opt.keying[0] = PJMEDIA_SRTP_KEYING_DTLS_SRTP;
            cfg.srtp_opt.keying[1] = PJMEDIA_SRTP_KEYING_SDES;
            break;
        case PJB_SRTP_DISABLED:
        default:
            cfg.use_srtp = PJMEDIA_SRTP_DISABLED;
            break;
    }

    /* ICE */
    cfg.ice_cfg_use = PJSUA_ICE_CONFIG_USE_CUSTOM;
    cfg.ice_cfg.enable_ice = acc_cfg->ice_enabled ? PJ_TRUE : PJ_FALSE;

    /* NAT rewrite */
    cfg.allow_via_rewrite = acc_cfg->allow_rewrite ? PJ_TRUE : PJ_FALSE;
    cfg.allow_sdp_nat_rewrite = acc_cfg->allow_rewrite ? PJ_TRUE : PJ_FALSE;
    cfg.allow_contact_rewrite = acc_cfg->allow_rewrite ? 2 : 0;

    /* Timers & keep-alive */
    cfg.reg_timeout = acc_cfg->reg_timeout > 0 ? acc_cfg->reg_timeout : 300;
    cfg.ka_interval = acc_cfg->ka_interval;
    cfg.use_timer = acc_cfg->disable_session_timer ? PJSUA_SIP_TIMER_INACTIVE : PJSUA_SIP_TIMER_OPTIONAL;

    /* RTP port range */
    if (acc_cfg->rtp_port_min > 0) {
        cfg.rtp_cfg.port = acc_cfg->rtp_port_min;
        if (acc_cfg->rtp_port_max > acc_cfg->rtp_port_min) {
            cfg.rtp_cfg.port_range = (unsigned)(acc_cfg->rtp_port_max - acc_cfg->rtp_port_min);
        }
    }

    g_main_acc_transport = acc_cfg->transport;

    pj_status_t status = pjsua_acc_add(&cfg, PJ_TRUE, &g_main_acc_id);
    if (status != PJ_SUCCESS) {
        g_main_acc_id = PJSUA_INVALID_ID;
        write_pj_err(err_buf, err_buf_len, "pjsua_acc_add failed", status);
        return PJB_ERR_ACCOUNT;
    }

    return PJB_OK;
}

int32_t pjb_local_account_set(bool enabled, char *err_buf, size_t err_buf_len) {
    if (!g_initialized) {
        write_err(err_buf, err_buf_len, "SIP engine is not initialized");
        return PJB_ERR_NOT_INITIALIZED;
    }
    ensure_pj_thread();

    if (enabled) {
        if (g_local_acc_id == PJSUA_INVALID_ID) {
            pj_bool_t is_default = (g_main_acc_id == PJSUA_INVALID_ID) ? PJ_TRUE : PJ_FALSE;
            pj_status_t status = pjsua_acc_add_local(g_udp_tp, is_default, &g_local_acc_id);
            if (status != PJ_SUCCESS) {
                g_local_acc_id = PJSUA_INVALID_ID;
                write_pj_err(err_buf, err_buf_len, "pjsua_acc_add_local failed", status);
                return PJB_ERR_ACCOUNT;
            }
        }
    } else {
        if (g_local_acc_id != PJSUA_INVALID_ID) {
            pjsua_acc_del(g_local_acc_id);
            g_local_acc_id = PJSUA_INVALID_ID;
        }
    }
    return PJB_OK;
}

int32_t pjb_call_make(const char *uri,
                      bool use_local_account,
                      int32_t *out_call_id,
                      char *err_buf,
                      size_t err_buf_len) {
    if (!g_initialized) {
        write_err(err_buf, err_buf_len, "SIP engine is not initialized");
        return PJB_ERR_NOT_INITIALIZED;
    }
    if (!uri || uri[0] == '\0') {
        write_err(err_buf, err_buf_len, "Destination URI is empty");
        return PJB_ERR_CALL;
    }
    ensure_pj_thread();

    pjsua_acc_id acc_id = PJSUA_INVALID_ID;
    if (use_local_account) {
        acc_id = g_local_acc_id;
    } else if (g_main_acc_id != PJSUA_INVALID_ID) {
        acc_id = g_main_acc_id;
    } else {
        acc_id = g_local_acc_id;
    }

    if (acc_id == PJSUA_INVALID_ID) {
        write_err(err_buf, err_buf_len, "No SIP account or local account is active");
        return PJB_ERR_CALL;
    }

    char uri_buf[512];
    snprintf(uri_buf, sizeof(uri_buf), "%s", uri);
    pj_str_t pj_uri = pj_str(uri_buf);

    pjsua_call_setting call_opt;
    pjsua_call_setting_default(&call_opt);
    call_opt.aud_cnt = 1;
    call_opt.vid_cnt = 0;

    pjsua_call_id call_id = PJSUA_INVALID_ID;
    pj_status_t status = pjsua_call_make_call(acc_id, &pj_uri, &call_opt, NULL, NULL, &call_id);
    if (status != PJ_SUCCESS) {
        write_pj_err(err_buf, err_buf_len, "pjsua_call_make_call failed", status);
        return PJB_ERR_CALL;
    }

    if (call_id >= 0 && call_id < PJSUA_MAX_CALLS) {
        g_call_muted[call_id] = false;
    }
    if (out_call_id) {
        *out_call_id = (int32_t)call_id;
    }
    return PJB_OK;
}

int32_t pjb_call_answer(int32_t call_id,
                        uint32_t status_code,
                        char *err_buf,
                        size_t err_buf_len) {
    if (!g_initialized) {
        write_err(err_buf, err_buf_len, "SIP engine is not initialized");
        return PJB_ERR_NOT_INITIALIZED;
    }
    ensure_pj_thread();

    pjsua_call_setting call_opt;
    pjsua_call_setting_default(&call_opt);
    call_opt.aud_cnt = 1;
    call_opt.vid_cnt = 0;

    unsigned code = status_code > 0 ? status_code : 200;
    pj_status_t status = pjsua_call_answer2((pjsua_call_id)call_id, &call_opt, code, NULL, NULL);
    if (status != PJ_SUCCESS) {
        write_pj_err(err_buf, err_buf_len, "pjsua_call_answer2 failed", status);
        return PJB_ERR_CALL;
    }
    return PJB_OK;
}

int32_t pjb_call_hangup(int32_t call_id,
                        uint32_t status_code,
                        char *err_buf,
                        size_t err_buf_len) {
    if (!g_initialized) {
        write_err(err_buf, err_buf_len, "SIP engine is not initialized");
        return PJB_ERR_NOT_INITIALIZED;
    }
    ensure_pj_thread();

    pj_status_t status = pjsua_call_hangup((pjsua_call_id)call_id, status_code, NULL, NULL);
    if (status != PJ_SUCCESS) {
        write_pj_err(err_buf, err_buf_len, "pjsua_call_hangup failed", status);
        return PJB_ERR_CALL;
    }
    return PJB_OK;
}

void pjb_call_hangup_all(void) {
    if (!g_initialized) {
        return;
    }
    ensure_pj_thread();
    pjsua_call_hangup_all();
}

int32_t pjb_call_set_hold(int32_t call_id,
                          bool on_hold,
                          char *err_buf,
                          size_t err_buf_len) {
    if (!g_initialized) {
        write_err(err_buf, err_buf_len, "SIP engine is not initialized");
        return PJB_ERR_NOT_INITIALIZED;
    }
    ensure_pj_thread();

    pj_status_t status;
    if (on_hold) {
        status = pjsua_call_set_hold((pjsua_call_id)call_id, NULL);
    } else {
        pjsua_call_setting call_opt;
        pjsua_call_setting_default(&call_opt);
        call_opt.flag = PJSUA_CALL_UNHOLD;
        call_opt.aud_cnt = 1;
        call_opt.vid_cnt = 0;
        status = pjsua_call_reinvite2((pjsua_call_id)call_id, &call_opt, NULL);
    }
    if (status != PJ_SUCCESS) {
        write_pj_err(err_buf, err_buf_len, on_hold ? "Hold failed" : "Unhold failed", status);
        return PJB_ERR_CALL;
    }
    return PJB_OK;
}

int32_t pjb_call_set_mute(int32_t call_id,
                          bool muted,
                          char *err_buf,
                          size_t err_buf_len) {
    if (!g_initialized) {
        write_err(err_buf, err_buf_len, "SIP engine is not initialized");
        return PJB_ERR_NOT_INITIALIZED;
    }
    ensure_pj_thread();

    if (call_id >= 0 && call_id < PJSUA_MAX_CALLS) {
        g_call_muted[call_id] = muted;
    }

    pjsua_call_info ci;
    pj_status_t status = pjsua_call_get_info((pjsua_call_id)call_id, &ci);
    if (status != PJ_SUCCESS) {
        write_pj_err(err_buf, err_buf_len, "pjsua_call_get_info failed", status);
        return PJB_ERR_CALL;
    }

    if (ci.conf_slot != PJSUA_INVALID_ID) {
        if (muted) {
            status = pjsua_conf_disconnect(0, ci.conf_slot);
        } else {
            status = pjsua_conf_connect(0, ci.conf_slot);
        }
        if (status != PJ_SUCCESS) {
            write_pj_err(err_buf, err_buf_len, "Conference bridge mute toggle failed", status);
            return PJB_ERR_CALL;
        }
    }
    return PJB_OK;
}

static pj_status_t send_dtmf_inband(int32_t call_id, const char *digits) {
    if (call_id < 0 || call_id >= PJSUA_MAX_CALLS) {
        return PJ_EINVAL;
    }
    pjsua_call_info ci;
    pj_status_t status = pjsua_call_get_info((pjsua_call_id)call_id, &ci);
    if (status != PJ_SUCCESS || ci.conf_slot == PJSUA_INVALID_ID) {
        return PJ_EINVALIDOP;
    }

    pjb_tonegen_slot_t *tg = &g_tonegens[call_id];
    if (!tg->port) {
        tg->pool = pjsua_pool_create("pjb_dtmf", 4096, 1024);
        if (!tg->pool) {
            return PJ_ENOMEM;
        }
        status = pjmedia_tonegen_create(tg->pool, 8000, 1, 160, 16, 0, &tg->port);
        if (status != PJ_SUCCESS) {
            cleanup_tonegen_for_call(call_id);
            return status;
        }
        status = pjsua_conf_add_port(tg->pool, tg->port, &tg->conf_slot);
        if (status != PJ_SUCCESS) {
            cleanup_tonegen_for_call(call_id);
            return status;
        }
    }

    pjsua_conf_connect(tg->conf_slot, ci.conf_slot);

    pjmedia_tone_digit d[16];
    size_t count = strlen(digits);
    if (count > PJ_ARRAY_SIZE(d)) {
        count = PJ_ARRAY_SIZE(d);
    }
    memset(d, 0, sizeof(d));
    for (size_t i = 0; i < count; ++i) {
        d[i].digit = digits[i];
        d[i].on_msec = 160;
        d[i].off_msec = 50;
        d[i].volume = 0;
    }
    return pjmedia_tonegen_play_digits(tg->port, (unsigned)count, d, 0);
}

int32_t pjb_call_send_dtmf(int32_t call_id,
                           const char *digits,
                           int32_t method,
                           char *err_buf,
                           size_t err_buf_len) {
    if (!g_initialized) {
        write_err(err_buf, err_buf_len, "SIP engine is not initialized");
        return PJB_ERR_NOT_INITIALIZED;
    }
    if (!digits || digits[0] == '\0') {
        return PJB_OK;
    }
    ensure_pj_thread();

    char digits_buf[64];
    snprintf(digits_buf, sizeof(digits_buf), "%s", digits);
    pj_str_t pj_digits = pj_str(digits_buf);

    pj_status_t status = PJ_SUCCESS;
    switch (method) {
        case PJB_DTMF_RFC2833:
            status = pjsua_call_dial_dtmf((pjsua_call_id)call_id, &pj_digits);
            break;

        case PJB_DTMF_SIP_INFO: {
            pjsua_call_send_dtmf_param param;
            pjsua_call_send_dtmf_param_default(&param);
            param.method = PJSUA_DTMF_METHOD_SIP_INFO;
            param.digits = pj_digits;
            status = pjsua_call_send_dtmf((pjsua_call_id)call_id, &param);
            break;
        }

        case PJB_DTMF_INBAND:
            status = send_dtmf_inband(call_id, digits_buf);
            break;

        case PJB_DTMF_AUTO:
        default:
            status = pjsua_call_dial_dtmf((pjsua_call_id)call_id, &pj_digits);
            if (status != PJ_SUCCESS) {
                status = send_dtmf_inband(call_id, digits_buf);
            }
            break;
    }

    if (status != PJ_SUCCESS) {
        write_pj_err(err_buf, err_buf_len, "DTMF send failed", status);
        return PJB_ERR_CALL;
    }
    return PJB_OK;
}

int32_t pjb_call_transfer_blind(int32_t call_id,
                                const char *target_uri,
                                char *err_buf,
                                size_t err_buf_len) {
    if (!g_initialized) {
        write_err(err_buf, err_buf_len, "SIP engine is not initialized");
        return PJB_ERR_NOT_INITIALIZED;
    }
    if (!target_uri || target_uri[0] == '\0') {
        write_err(err_buf, err_buf_len, "Transfer target URI is empty");
        return PJB_ERR_CALL;
    }
    ensure_pj_thread();

    char dest_buf[512];
    snprintf(dest_buf, sizeof(dest_buf), "%s", target_uri);
    pj_str_t pj_dest = pj_str(dest_buf);

    pj_status_t status = pjsua_call_xfer((pjsua_call_id)call_id, &pj_dest, NULL);
    if (status != PJ_SUCCESS) {
        write_pj_err(err_buf, err_buf_len, "Blind transfer failed", status);
        return PJB_ERR_CALL;
    }
    return PJB_OK;
}

int32_t pjb_call_transfer_attended(int32_t call_id,
                                   int32_t target_call_id,
                                   char *err_buf,
                                   size_t err_buf_len) {
    if (!g_initialized) {
        write_err(err_buf, err_buf_len, "SIP engine is not initialized");
        return PJB_ERR_NOT_INITIALIZED;
    }
    ensure_pj_thread();

    pj_status_t status = pjsua_call_xfer_replaces((pjsua_call_id)call_id,
                                                  (pjsua_call_id)target_call_id,
                                                  0,
                                                  NULL);
    if (status != PJ_SUCCESS) {
        write_pj_err(err_buf, err_buf_len, "Attended transfer failed", status);
        return PJB_ERR_CALL;
    }
    return PJB_OK;
}

int32_t pjb_audio_refresh_devices(void) {
    if (!g_initialized) {
        return PJB_ERR_NOT_INITIALIZED;
    }
    ensure_pj_thread();
    pj_status_t status = pjmedia_aud_dev_refresh();
    return (status == PJ_SUCCESS) ? PJB_OK : PJB_ERR_AUDIO;
}

int32_t pjb_audio_list_devices(pjb_audio_device_t *out_devices, int32_t max_count) {
    if (!g_initialized || !out_devices || max_count <= 0) {
        return 0;
    }
    ensure_pj_thread();

    unsigned count = (unsigned)max_count;
    if (count > 64) {
        count = 64;
    }
    pjmedia_aud_dev_info infos[64];
    pj_status_t status = pjsua_enum_aud_devs(infos, &count);
    if (status != PJ_SUCCESS) {
        return 0;
    }

    for (unsigned i = 0; i < count; ++i) {
        out_devices[i].index = (int32_t)i;
        snprintf(out_devices[i].name, sizeof(out_devices[i].name), "%s", infos[i].name);
        out_devices[i].input_channels = (int32_t)infos[i].input_count;
        out_devices[i].output_channels = (int32_t)infos[i].output_count;
    }
    return (int32_t)count;
}

int32_t pjb_audio_set_devices(int32_t capture_idx,
                              int32_t playback_idx,
                              char *err_buf,
                              size_t err_buf_len) {
    if (!g_initialized) {
        write_err(err_buf, err_buf_len, "SIP engine is not initialized");
        return PJB_ERR_NOT_INITIALIZED;
    }
    ensure_pj_thread();

    pjsua_snd_dev_param prm;
    pjsua_snd_dev_param_default(&prm);
    prm.capture_dev = capture_idx;
    prm.playback_dev = playback_idx;
    prm.mode = 0;

    pj_status_t status = pjsua_set_snd_dev2(&prm);
    if (status != PJ_SUCCESS) {
        prm.mode = PJSUA_SND_DEV_SPEAKER_ONLY;
        status = pjsua_set_snd_dev2(&prm);
    }
    if (status != PJ_SUCCESS) {
        write_pj_err(err_buf, err_buf_len, "pjsua_set_snd_dev2 failed", status);
        return PJB_ERR_AUDIO;
    }
    return PJB_OK;
}

void pjb_audio_set_null_dev(void) {
    if (!g_initialized) {
        return;
    }
    ensure_pj_thread();
    pjsua_set_null_snd_dev();
}

void pjb_audio_set_levels(float input_gain, float output_gain) {
    if (!g_initialized) {
        return;
    }
    ensure_pj_thread();
    if (input_gain < 0.0f) input_gain = 0.0f;
    if (output_gain < 0.0f) output_gain = 0.0f;
    /* Port 0 is the sound device: rx = mic -> bridge, tx = bridge -> speaker */
    pjsua_conf_adjust_rx_level(0, input_gain);
    pjsua_conf_adjust_tx_level(0, output_gain);
}

void pjb_audio_get_vu_levels(float *out_tx, float *out_rx) {
    if (out_tx) *out_tx = 0.0f;
    if (out_rx) *out_rx = 0.0f;
    if (!g_initialized) {
        return;
    }
    ensure_pj_thread();

    unsigned bridge_to_speaker = 0;
    unsigned mic_to_bridge = 0;
    if (pjsua_conf_get_signal_level(0, &bridge_to_speaker, &mic_to_bridge) == PJ_SUCCESS) {
        if (out_tx) {
            float tx = (float)mic_to_bridge / 255.0f;
            *out_tx = tx > 1.0f ? 1.0f : tx;
        }
        if (out_rx) {
            float rx = (float)bridge_to_speaker / 255.0f;
            *out_rx = rx > 1.0f ? 1.0f : rx;
        }
    }
}

int32_t pjb_codecs_list(pjb_codec_info_t *out_codecs, int32_t max_count) {
    if (!g_initialized || !out_codecs || max_count <= 0) {
        return 0;
    }
    ensure_pj_thread();

    unsigned count = (unsigned)max_count;
    if (count > 64) {
        count = 64;
    }
    pjsua_codec_info infos[64];
    pj_status_t status = pjsua_enum_codecs(infos, &count);
    if (status != PJ_SUCCESS) {
        return 0;
    }

    for (unsigned i = 0; i < count; ++i) {
        copy_pj_str(&infos[i].codec_id, out_codecs[i].id, sizeof(out_codecs[i].id));
        out_codecs[i].priority = infos[i].priority;
    }
    return (int32_t)count;
}

int32_t pjb_codecs_set_priority(const char *codec_id, uint8_t priority) {
    if (!g_initialized || !codec_id || codec_id[0] == '\0') {
        return PJB_ERR_NOT_INITIALIZED;
    }
    ensure_pj_thread();

    char id_buf[128];
    snprintf(id_buf, sizeof(id_buf), "%s", codec_id);
    pj_str_t pj_id = pj_str(id_buf);

    pj_status_t status = pjsua_codec_set_priority(&pj_id, (pj_uint8_t)priority);
    return (status == PJ_SUCCESS) ? PJB_OK : PJB_ERR_GENERAL;
}

int32_t pjb_call_get_stats(int32_t call_id, pjb_call_stats_t *out_stats) {
    if (!g_initialized || !out_stats) {
        return PJB_ERR_NOT_INITIALIZED;
    }
    ensure_pj_thread();

    memset(out_stats, 0, sizeof(*out_stats));

    if (!pjsua_call_is_active((pjsua_call_id)call_id) ||
        !pjsua_call_has_media((pjsua_call_id)call_id)) {
        return PJB_ERR_CALL;
    }

    pjsua_call_info ci;
    if (pjsua_call_get_info((pjsua_call_id)call_id, &ci) != PJ_SUCCESS) {
        return PJB_ERR_CALL;
    }

    int audio_med_idx = -1;
    for (unsigned i = 0; i < ci.media_cnt; ++i) {
        if (ci.media[i].type == PJMEDIA_TYPE_AUDIO &&
            ci.media[i].status != PJSUA_CALL_MEDIA_NONE) {
            audio_med_idx = (int)i;
            break;
        }
    }
    if (audio_med_idx < 0) {
        return PJB_ERR_CALL;
    }

    query_call_media_details((pjsua_call_id)call_id,
                             &out_stats->is_srtp,
                             out_stats->codec_name,
                             sizeof(out_stats->codec_name),
                             &out_stats->clock_rate,
                             out_stats->remote_rtp_addr,
                             sizeof(out_stats->remote_rtp_addr));

    pjsua_stream_stat st;
    if (pjsua_call_get_stream_stat((pjsua_call_id)call_id, (unsigned)audio_med_idx, &st) != PJ_SUCCESS) {
        return PJB_ERR_CALL;
    }

    out_stats->rx_packets = st.rtcp.rx.pkt;
    out_stats->tx_packets = st.rtcp.tx.pkt;
    out_stats->rx_loss = st.rtcp.rx.loss;
    out_stats->jitter_ms = (double)st.rtcp.rx.jitter.last / 1000.0;
    out_stats->rtt_ms = (double)st.rtcp.rtt.last / 1000.0;

    return PJB_OK;
}
