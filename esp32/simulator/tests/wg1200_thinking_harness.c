/*
 * Copyright (c) Meta Platforms, Inc. and affiliates.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

/* The WG1200's own turn, with the production UI built as its firmware is
 * (CONFIG_MUSE_BOARD_WXM_WG1200, no v1.0 home): while it thinks the face
 * stays, the ring spins and the state label follows Muse's status; the sent
 * prompt stays off the caption lines; the reply's page comes with Speaking.
 * Argument: a directory for a picture of each step (optional). */
#undef NDEBUG
#include <assert.h>
#include <stdio.h>
#include "sim_board.h"
#include "sim_platform.h"
#include "sim_services.h"
/* As the firmware's build, which has no BLE gadget audio: the face, not the home. */
#include "../../components/muse/muse_home_ui.h"
#undef MUSE_HOME_UI
#define MUSE_HOME_UI 0
#include "../../components/muse/muse_ui.c"

static int s_weather_cards;

void muse_settings_ui_trigger_wg1200_weather_card(void)
{
    s_weather_cards++;
}

static const char *s_shots;

static void shot(const char *name)
{
    if (!s_shots) {
        return;
    }
    lv_obj_update_layout(lv_screen_active());
    lv_draw_buf_t *buf = lv_snapshot_take(lv_screen_active(), LV_COLOR_FORMAT_RGB565);   /* as send_snapshot() */
    assert(buf);
    char path[512];
    snprintf(path, sizeof(path), "%s/%s.ppm", s_shots, name);
    FILE *out = fopen(path, "wb");
    assert(out);
    fprintf(out, "P6\n%u %u\n255\n", (unsigned)buf->header.w, (unsigned)buf->header.h);
    for (uint32_t y = 0; y < buf->header.h; y++) {
        const uint8_t *row = buf->data + (size_t)y * buf->header.stride;
        for (uint32_t x = 0; x < buf->header.w; x++) {
            unsigned px = row[x * 2] | row[x * 2 + 1] << 8;
            fputc((px >> 11) * 255 / 31, out);
            fputc((px >> 5 & 63) * 255 / 63, out);
            fputc((px & 31) * 255 / 31, out);
        }
    }
    fclose(out);
    lv_draw_buf_destroy(buf);
}

static const char *state(void)
{
    return lv_label_get_text(s_state_lbl);
}

static bool hidden(lv_obj_t *obj)
{
    return lv_obj_has_flag(obj, LV_OBJ_FLAG_HIDDEN);
}

/* Thinking on the face: the ring up and moving, no reply page, no prompt. */
static void check_thinking(float now, const char *label)
{
    update_status(MUSE_MODE_THINKING, now);
    assert(strcmp(state(), label) == 0);
    assert(!hidden(s_state_lbl));
    assert(s_answer < 0 && hidden(s_reply_lbl));
    assert(!hidden(s_ring) && s_ring_value < 0);   /* spinning: the indicator's angles, not a value */
    assert(hidden(s_caption_lbl) && !lv_label_get_text(s_caption_lbl)[0]);
}

int main(int argc, char **argv)
{
    s_shots = argc > 1 ? argv[1] : NULL;
    setenv("MUSE_SIM_BOARD", "wg1200", 1);
    sim_time_reset();
    sim_services_reset();
    lv_init();
    muse_state_init();
    muse_board = sim_board_get();
    assert(muse_board->touch && muse_board->width == 480 && !muse_board->audio_init);
    assert(muse_ui_start() == ESP_OK);
    assert(!s_home && s_ring && s_reply_lbl);
    s_idle_name = MODE_NAMES[MUSE_MODE_IDLE];   /* on Wi-Fi with Muse reachable (update_chrome) */

    muse_state_set_presence(MUSE_PRESENCE_IDLE, "online");
    update_status(MUSE_MODE_IDLE, 0.5f);
    assert(strcmp(state(), "Ready") == 0);
    shot("1-idle");

    /* A swipe down: the prompt goes out, and no status has come yet. */
    muse_state_set_caption("SENT: You are Muse on a WeatherXM WG1200. Show the weather card for my station.");
    check_thinking(1.0f, "Thinking");
    lv_color_t thinking = lv_obj_get_style_text_color(s_state_lbl, 0);
    shot("2-thinking-before-status");

    /* The server's labels as they change, in Thinking's colour throughout. */
    muse_state_set_presence(MUSE_PRESENCE_BUSY, "Searching weather");
    check_thinking(1.4f, "Searching weather");
    assert(lv_label_get_long_mode(s_state_lbl) == LV_LABEL_LONG_MODE_DOTS);
    assert(lv_color_eq(lv_obj_get_style_text_color(s_state_lbl, 0), thinking));
    shot("3-thinking-searching-weather");
    muse_state_set_presence(MUSE_PRESENCE_BUSY, "Working");
    check_thinking(1.8f, "Working");
    shot("4-thinking-working");
    muse_state_set_presence(MUSE_PRESENCE_BUSY, "Checking the WeatherXM forecast for your station in Athens");
    check_thinking(2.0f, "Checking the WeatherXM forecast for your station in Athens");
    assert(lv_obj_get_width(s_state_lbl) <= s_w * 3 / 5);   /* one line inside the ring, cut with dots */
    shot("5-thinking-long-status");
    /* The prompt's next page, and a status without a label. */
    muse_state_set_caption("for my station. Keep it short.");
    muse_state_set_presence(MUSE_PRESENCE_BUSY, NULL);
    check_thinking(2.2f, "Thinking");
    muse_state_set_presence(MUSE_PRESENCE_BUSY, "Writing reply");
    check_thinking(2.4f, "Writing reply");

    /* The reply: its page, which hides a rectangle's ring, and no status. */
    muse_state_set_caption("Athens: 18 C, light rain until 3 pm.");
    update_status(MUSE_MODE_SPEAKING, 3.0f);
    assert(!state()[0]);
    assert(s_answer >= 0 && !hidden(s_reply_lbl) && hidden(s_ring) && hidden(s_caption_lbl));
    assert(strcmp(lv_label_get_text(s_reply_lbl), "Athens: 18 C, light rain until 3 pm.") == 0);
    shot("6-speaking-reply");

    /* Done: Ready again, the ring back and still. */
    muse_state_set_presence(MUSE_PRESENCE_IDLE, "online");
    muse_state_set_caption("%s", "");
    update_status(MUSE_MODE_IDLE, 4.0f);
    assert(strcmp(state(), "Ready") == 0);
    assert(s_answer < 0 && hidden(s_reply_lbl) && !hidden(s_ring) && s_ring_value == 0);
    assert(hidden(s_caption_lbl));
    shot("7-idle-again");

    /* A phone's request while idle is as it was: Working's label. */
    muse_state_set_presence(MUSE_PRESENCE_BUSY, NULL);
    update_status(MUSE_MODE_IDLE, 4.5f);
    assert(strcmp(state(), "Working") == 0);
    muse_state_set_presence(MUSE_PRESENCE_IDLE, "online");

    /* A turn that fails: the caption it kept while thinking shows with the error. */
    muse_state_set_caption("SENT: What's the weather?");
    check_thinking(5.0f, "Thinking");
    muse_state_set_caption("CAN'T REACH MUSE");
    check_thinking(5.2f, "Thinking");
    update_status(MUSE_MODE_ERROR, 5.4f);   /* no new caption: the one from before the error */
    assert(strcmp(state(), "Error") == 0);
    assert(!hidden(s_caption_lbl) && strcmp(lv_label_get_text(s_caption_lbl), "Can't reach Muse") == 0);
    shot("8-error-caption");

    /* An approval asked for mid-turn says so. */
    muse_state_set_caption("SENT: Order an umbrella.");
    muse_state_set_presence(MUSE_PRESENCE_APPROVAL, NULL);
    check_thinking(6.0f, "Needs approval");
    assert(s_weather_cards == 0);
    puts("wg1200 thinking: status in the state label, ring spinning, prompt off the caption lines");
    return 0;
}
