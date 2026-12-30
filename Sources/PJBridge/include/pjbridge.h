#ifndef PJBRIDGE_H
#define PJBRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Status codes */
enum {
    PJB_OK                   =  0,
    PJB_ERR_NOT_INITIALIZED  = -1,
    PJB_ERR_GENERAL          = -2,
    PJB_ERR_INVALID_TLS_FILE = -3,
    PJB_ERR_TLS_TRANSPORT    = -4,
    PJB_ERR_ACCOUNT          = -5,
    PJB_ERR_CALL             = -6,
    PJB_ERR_AUDIO            = -7
};

/* SIP Transport types */
typedef enum pjb_transport_t {
    PJB_TRANSPORT_UDP = 0,
    PJB_TRANSPORT_TCP = 1,
    PJB_TRANSPORT_TLS = 2
} pjb_transport_t;

/* SRTP modes */
typedef enum pjb_srtp_mode_t {
    PJB_SRTP_DISABLED  = 0,
    PJB_SRTP_OPTIONAL  = 1,
    PJB_SRTP_MANDATORY = 2,
    PJB_SRTP_DTLS      = 3,
    PJB_SRTP_DTLS_SDES = 4
} pjb_srtp_mode_t;

/* TLS protocol methods */
typedef enum pjb_tls_method_t {
    PJB_TLS_METHOD_AUTO  = 0,
    PJB_TLS_METHOD_TLS12 = 1,
    PJB_TLS_METHOD_TLS13 = 2
} pjb_tls_method_t;

/* DTMF modes */
typedef enum pjb_dtmf_method_t {
    PJB_DTMF_AUTO     = 0,
    PJB_DTMF_RFC2833  = 1,
    PJB_DTMF_SIP_INFO = 2,
    PJB_DTMF_INBAND   = 3
} pjb_dtmf_method_t;

/* Call states */
typedef enum pjb_call_state_t {
    PJB_CALL_STATE_NULL         = 0,
    PJB_CALL_STATE_CALLING      = 1,
    PJB_CALL_STATE_INCOMING     = 2,
    PJB_CALL_STATE_EARLY        = 3,
    PJB_CALL_STATE_CONNECTING   = 4,
    PJB_CALL_STATE_CONFIRMED    = 5,
    PJB_CALL_STATE_DISCONNECTED = 6
} pjb_call_state_t;

/* Callback table */
typedef struct pjb_callbacks_t {
    void *user_data;
    void (*on_reg_state)(int32_t acc_id,
                         bool is_active,
                         int32_t status_code,
                         const char *reason,
                         int32_t transport,
                         void *user_data);
    void (*on_incoming_call)(int32_t call_id,
                             const char *remote_uri,
                             const char *display_name,
                             bool is_local,
                             void *user_data);
    void (*on_call_state)(int32_t call_id,
                          int32_t state,
                          int32_t status_code,
                          const char *status_text,
                          const char *remote_uri,
                          const char *display_name,
                          void *user_data);
    void (*on_call_media_state)(int32_t call_id,
                                bool is_active,
                                bool is_on_hold,
                                bool is_srtp,
                                const char *codec_name,
                                void *user_data);
    void (*on_transfer_status)(int32_t call_id,
                               int32_t status_code,
                               const char *status_text,
                               bool is_final,
                               void *user_data);
    void (*on_log)(int32_t level,
                   const char *text,
                   void *user_data);
} pjb_callbacks_t;

/* Engine initialization configuration */
typedef struct pjb_init_config_t {
    uint16_t local_port;
    uint16_t rtp_port_min;
    uint16_t rtp_port_max;
    const char *user_agent;
    const char *stun_servers;
    const char *dns_srv_servers;
    bool echo_cancellation;
    bool vad_enabled;
} pjb_init_config_t;

/* TLS transport configuration */
typedef struct pjb_tls_config_t {
    bool verify_server;
    bool verify_client;
    const char *ca_list_file;
    const char *cert_file;
    const char *privkey_file;
    const char *password;
    int32_t method;
    const char *server_name;
} pjb_tls_config_t;

/* SIP account configuration */
typedef struct pjb_account_config_t {
    const char *server;
    const char *domain;
    const char *username;
    const char *auth_id;
    const char *password;
    const char *display_name;
    const char *outbound_proxy;
    int32_t transport;
    int32_t srtp_mode;
    bool ice_enabled;
    bool allow_rewrite;
    uint32_t reg_timeout;
    uint32_t ka_interval;
    bool disable_session_timer;
    uint16_t rtp_port_min;
    uint16_t rtp_port_max;
} pjb_account_config_t;

/* Audio device descriptor */
typedef struct pjb_audio_device_t {
    int32_t index;
    char name[256];
    int32_t input_channels;
    int32_t output_channels;
} pjb_audio_device_t;

/* Codec descriptor */
typedef struct pjb_codec_info_t {
    char id[128];
    uint8_t priority;
} pjb_codec_info_t;

/* Live RTP/RTCP call statistics */
typedef struct pjb_call_stats_t {
    char codec_name[64];
    int32_t clock_rate;
    bool is_srtp;
    char remote_rtp_addr[128];
    uint32_t rx_packets;
    uint32_t tx_packets;
    uint32_t rx_loss;
    double jitter_ms;
    double rtt_ms;
} pjb_call_stats_t;

/* Lifecycle */
int32_t pjb_init(const pjb_init_config_t *config,
                 const pjb_callbacks_t *callbacks,
                 char *err_buf,
                 size_t err_buf_len);
void pjb_destroy(void);
uint16_t pjb_get_bound_udp_port(void);
int32_t pjb_handle_ip_change(char *err_buf, size_t err_buf_len);

/* Transport & Accounts */
int32_t pjb_tls_configure(const pjb_tls_config_t *tls_cfg,
                          char *err_buf,
                          size_t err_buf_len);
int32_t pjb_account_set(const pjb_account_config_t *acc_cfg,
                        char *err_buf,
                        size_t err_buf_len);
void pjb_account_remove(void);
int32_t pjb_local_account_set(bool enabled, char *err_buf, size_t err_buf_len);

/* Call Control */
int32_t pjb_call_make(const char *uri,
                      bool use_local_account,
                      int32_t *out_call_id,
                      char *err_buf,
                      size_t err_buf_len);
int32_t pjb_call_answer(int32_t call_id,
                        uint32_t status_code,
                        char *err_buf,
                        size_t err_buf_len);
int32_t pjb_call_hangup(int32_t call_id,
                        uint32_t status_code,
                        char *err_buf,
                        size_t err_buf_len);
void pjb_call_hangup_all(void);
int32_t pjb_call_set_hold(int32_t call_id,
                          bool on_hold,
                          char *err_buf,
                          size_t err_buf_len);
int32_t pjb_call_set_mute(int32_t call_id,
                          bool muted,
                          char *err_buf,
                          size_t err_buf_len);
int32_t pjb_call_send_dtmf(int32_t call_id,
                           const char *digits,
                           int32_t method,
                           char *err_buf,
                           size_t err_buf_len);
int32_t pjb_call_transfer_blind(int32_t call_id,
                                const char *target_uri,
                                char *err_buf,
                                size_t err_buf_len);
int32_t pjb_call_transfer_attended(int32_t call_id,
                                   int32_t target_call_id,
                                   char *err_buf,
                                   size_t err_buf_len);

/* Audio & Codecs */
int32_t pjb_audio_refresh_devices(void);
int32_t pjb_audio_list_devices(pjb_audio_device_t *out_devices, int32_t max_count);
int32_t pjb_audio_set_devices(int32_t capture_idx,
                              int32_t playback_idx,
                              char *err_buf,
                              size_t err_buf_len);
void pjb_audio_set_null_dev(void);
void pjb_audio_set_levels(float input_gain, float output_gain);
void pjb_audio_get_vu_levels(float *out_tx, float *out_rx);

int32_t pjb_codecs_list(pjb_codec_info_t *out_codecs, int32_t max_count);
int32_t pjb_codecs_set_priority(const char *codec_id, uint8_t priority);

/* Statistics */
int32_t pjb_call_get_stats(int32_t call_id, pjb_call_stats_t *out_stats);

#ifdef __cplusplus
}
#endif

#endif /* PJBRIDGE_H */
