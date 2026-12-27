const uint16_t PROGMEM keymaps[][MATRIX_ROWS][MATRIX_COLS] = {
const uint16_t PROGMEM caps_word_combo[] = {KC_C, KC_V, COMBO_END};
const uint16_t PROGMEM prev_app_combo[]  = {HM_F, HM_J, COMBO_END};
const uint16_t PROGMEM waiting_combo[]   = {HM_D, HM_K, COMBO_END};
    COMBO(caps_word_combo, CW_TOGG),
    COMBO(prev_app_combo, PREV_APP),
    COMBO(waiting_combo, NEXT_WAITING),
const key_override_t left_curly_bracket_key_override  = ko_make_with_layers_negmods_and_options(MOD_MASK_CTRL, KC_COMM, KC_LCBR, ~0, MOD_MASK_SA, ko_option_activation_trigger_down);
const key_override_t left_bracket_key_override        = ko_make_with_layers_negmods_and_options(MOD_MASK_ALT, KC_COMM, KC_LBRC, ~0, MOD_MASK_CS, ko_option_activation_trigger_down);
const key_override_t tilde_key_override               = ko_make_with_layers_negmods_and_options(MOD_MASK_CS, KC_COMM, KC_TILD, ~0, MOD_MASK_ALT, ko_option_activation_trigger_down);
const key_override_t backslash_key_override           = ko_make_with_layers_negmods_and_options(MOD_MASK_SA, KC_COMM, KC_BSLS, ~0, MOD_MASK_CTRL, ko_option_activation_trigger_down);
const key_override_t right_curly_bracket_key_override = ko_make_with_layers_negmods_and_options(MOD_MASK_CTRL, KC_DOT, KC_RCBR, ~0, MOD_MASK_SA, ko_option_activation_trigger_down);
const key_override_t right_bracket_key_override       = ko_make_with_layers_negmods_and_options(MOD_MASK_ALT, KC_DOT, KC_RBRC, ~0, MOD_MASK_CS, ko_option_activation_trigger_down);
const key_override_t underscore_key_override          = ko_make_with_layers_negmods_and_options(MOD_MASK_CS, KC_DOT, KC_UNDS, ~0, MOD_MASK_ALT, ko_option_activation_trigger_down);
const key_override_t pipe_key_override                = ko_make_with_layers_negmods_and_options(MOD_MASK_SA, KC_DOT, KC_PIPE, ~0, MOD_MASK_CTRL, ko_option_activation_trigger_down);
const key_override_t left_parenthesis_key_override    = ko_make_with_layers_negmods_and_options(MOD_MASK_SA, KC_X, LSFT(KC_9), ~0, MOD_MASK_CTRL, ko_option_activation_trigger_down);
const key_override_t right_parenthesis_key_override   = ko_make_with_layers_negmods_and_options(MOD_MASK_SA, KC_C, LSFT(KC_0), ~0, MOD_MASK_CTRL, ko_option_activation_trigger_down);
const key_override_t space_key_override               = ko_make_with_layers_negmods_and_options(MOD_MASK_SHIFT, KC_SPACE, KC_ESC, ~0, MOD_MASK_CA, ko_option_activation_trigger_down);
const key_override_t enter_key_override               = ko_make_with_layers_negmods_and_options(MOD_MASK_CS, CMD_ENT, KC_GRV, ~0, MOD_MASK_ALT, ko_option_activation_trigger_down);
const key_override_t delete_word_key_override         = ko_make_when(MOD_MASK_SHIFT, NAV_BS, A(KC_BSPC), MOD_MASK_CAG, backspace_tapped);
