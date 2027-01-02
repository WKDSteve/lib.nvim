-- TESTS/run.lua — headless test runner for lib.nvim.
--
-- Run from the repo root:
--   nvim -n -i NONE --headless -u NONE -c "set rtp+=." -c "luafile TESTS/run.lua" -c "qa!"
-- or:
--   nvim -n -i NONE --headless -u NONE -l TESTS/run.lua
--
-- Loads every *_spec.lua listed below, runs it against the shared harness,
-- prints a per-spec result, runs EVERY spec even after a failure, and exits non-zero at the end if any failed.
--
-- One spec, or a few (only with `-l`, which hands the names over):
--   nvim -n -i NONE --headless -u NONE -l TESTS/run.lua tree_spec.lua tree_gaps

-- What the metrics line at the end needs, taken before a spec can change it. A run started by a spec of this
-- run is part of it: its own line is switched off the way testing.nvim does it for what a run starts.
local started, outer_env, outer_cwd = vim.uv.hrtime(), vim.fn.environ(), vim.fn.getcwd()
vim.env.TESTING_METRICS = "off"

-- Make the repo importable whether invoked via -l (cwd) or luafile.
vim.opt.rtp:append(vim.fn.getcwd())

-- A headless runner never writes the developer's system clipboard: `+` and `*` are two stores in
-- this process. Without a `g:clipboard` the editor finds a tool on the first register access
-- (`win32yank.exe` ships with the Windows build) and every clipboard spec below (copy_to_clipboard_spec
-- writes "lib_spec_copy_to_clipboard_marker_b") lands on the user's clipboard -- seen on two machines
-- while suites ran in the background. The same provider testing.nvim installs in its children
-- (`testing.child.clipboard`); an editor with a UI keeps its clipboard.
if vim.g.clipboard == nil and #vim.api.nvim_list_uis() == 0 then
  local store = { ["+"] = { {}, "v" }, ["*"] = { {}, "v" } }
  local copy, paste = {}, {}
  for _, reg in ipairs({ "+", "*" }) do
    copy[reg] = function(lines, regtype)
      store[reg] = { vim.deepcopy(lines), type(regtype) == "string" and regtype or "v" }
    end
    paste[reg] = function()
      return { vim.deepcopy(store[reg][1]), store[reg][2] }
    end
  end
  vim.g.clipboard =
    { name = "lib-spec-fake-clipboard", copy = copy, paste = paste, cache_enabled = 0 }
end

-- git's messages in English: some specs check its own wording, which is translated under a non-English locale.
vim.env.LANGUAGE = "C"

-- runtime-analysis.nvim is a runtime dependency of telemetry_wrap_spec.lua
-- only (the thin caller instrumenting `require("lib")` now lives there) —
-- the same candidate search runtime-analysis.nvim's own run.lua uses
-- to find lib.nvim, mirrored back. Not fatal if missing: that one spec fails
-- with a clear `require` error rather than the whole runner refusing to start.
local function add_runtime_analysis()
  if pcall(require, "runtime-analysis.telemetry") then
    return
  end
  local candidates = {}
  if vim.env.RUNTIME_ANALYSIS_DIR and vim.env.RUNTIME_ANALYSIS_DIR ~= "" then
    candidates[#candidates + 1] = vim.env.RUNTIME_ANALYSIS_DIR
  end
  candidates[#candidates + 1] = vim.fn.getcwd() .. "/.deps/runtime-analysis.nvim"
  candidates[#candidates + 1] = vim.fs.dirname(vim.fn.getcwd()) .. "/runtime-analysis.nvim"
  -- a task worktree (`<repos>/.wt/...`) has no such sibling: look in the repos folder as well
  if vim.env.REPOS_DIR and vim.env.REPOS_DIR ~= "" then
    candidates[#candidates + 1] = vim.env.REPOS_DIR .. "/runtime-analysis.nvim"
  end
  for _, dir in ipairs(candidates) do
    if dir and vim.fn.isdirectory(dir) == 1 then
      vim.opt.rtp:append(dir)
      if pcall(require, "runtime-analysis.telemetry") then
        return
      end
    end
  end
end

add_runtime_analysis()

local dir = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local H = dofile(dir .. "harness.lua")

local specs = {
  "harness_spec.lua",
  "anonymize_spec.lua",
  "composer_help_modifiers_spec.lua",
  "ui_kit_picker_pending_submit_spec.lua",
  "ui_kit_picker_spec_opt_spec.lua",
  "ui_kit_compare_pending_query_spec.lua",
  "ui_kit_typed_ahead_query_spec.lua",
  "ui_kit_compare_kept_query_spec.lua",
  "ui_kit_chip_zindex_spec.lua",
  "ui_kit_chip_tabclose_spec.lua",
  "ui_kit_chip_hidden_text_spec.lua",
  "fs_copy_file_same_spec.lua",
  "ui_kit_message_log_unload_trim_spec.lua",
  "ui_kit_message_log_hint_side_spec.lua",
  "ui_kit_sidebar_wiped_spec.lua",
  "deps_project_waiters_spec.lua",
  "deps_multiline_why_spec.lua",
  "deps_buffer_name_spec.lua",
  "composer_docgen_markers_spec.lua",
  "polymorphic_rootresolver_spec.lua",
  "logger_spec.lua",
  "logger_flush_spec.lua",
  "logger_fast_event_spec.lua",
  "notify_popup_spec.lua",
  "notify_popup_fallback_spec.lua",
  "notify_min_level_spec.lua",
  "notify_min_level_fast_spec.lua",
  "pick_spec.lua",
  "pick_move_spec.lua",
  "pick_auto_spec.lua",
  "pick_engine_spec.lua",
  "pick_engine_real_telescope_spec.lua",
  "pick_engine_real_snacks_spec.lua",
  "pick_engine_real_fzf_spec.lua",
  "pick_location_spec.lua",
  "pick_location_real_spec.lua",
  "pick_core_query_spec.lua",
  "pick_core_fzf_spec.lua",
  "pick_core_topk_spec.lua",
  "pick_core_scheduler_spec.lua",
  "pick_core_session_spec.lua",
  "echo_spec.lua",
  "messages_spec.lua",
  "output_spec.lua",
  "output_viewer_spec.lua",
  "progress_echo_style_spec.lua",
  "progress_float_style_spec.lua",
  "progress_kit_style_spec.lua",
  "autocmd_spec.lua",
  "autocmd_write_guard_spec.lua",
  "keymap_registry_spec.lua",
  "keymap_cheatsheet_spec.lua",
  "registry_spec.lua",
  "debounce_spec.lua",
  "lib_verb_flags_spec.lua",
  "explorer_spec.lua",
  "explorer_netrw_spec.lua",
  "count_spec.lua",
  "binaries_spec.lua",
  "lastcmd_spec.lua",
  "keymap_modifier_spec.lua",
  "keymap_modifier_restore_spec.lua",
  "autocmd_dispatcher_spec.lua",
  "autocmd_docs_spec.lua",
  "usercmd_registry_spec.lua",
  "bindings_audit_spec.lua",
  "bindings_checklist_points_spec.lua",
  "keymap_portability_spec.lua",
  "keymap_tap_spec.lua",
  "keymap_runtime_spec.lua",
  "dev_duplicates_spec.lua",
  "dev_missing_folder_spec.lua",
  "dev_notify_scan_spec.lua",
  "dev_handrolled_scan_spec.lua",
  "dev_handrolled_scan_restart_spec.lua",
  "dev_pattern_usage_spec.lua",
  "patterns_usage_gate_spec.lua",
  "listeners_spec.lua",
  "ordered_map_spec.lua",
  "hooks_equivalence_spec.lua",
  "progress_fanout_spec.lua",
  "dev_deprecations_spec.lua",
  "dev_reload_spec.lua",
  "dev_registration_audit_spec.lua",
  "markdown_table_spec.lua",
  "markdown_table_indent_spec.lua",
  "strings_trim_spec.lua",
  "strings_nul_safe_spec.lua",
  "strings_strip_bom_spec.lua",
  "fs_json_read_bom_spec.lua",
  "strings_safe_spec.lua",
  "strings_utf8_spec.lua",
  "strings_case_style_spec.lua",
  "strings_change_case_spec.lua",
  "lua_ls_module_path_spec.lua",
  "scoring_spec.lua",
  "window_matches_spec.lua",
  "window_best_target_spec.lua",
  "window_border_spec.lua",
  "tab_buffers_spec.lua",
  "move_buffer_to_tab_spec.lua",
  "ts_regions_spec.lua",
  "terminal_capabilities_spec.lua",
  "terminal_spawn_spec.lua",
  "terminal_ask_spec.lua",
  "fs_read_bounded_spec.lua",
  "fs_same_file_spec.lua",
  "fs_same_file_callers_spec.lua",
  "fs_jsonl_spec.lua",
  "frontmatter_spec.lua",
  "view_file_spec.lua",
  "markdown_link_cursor_spec.lua",
  "window_previous_spec.lua",
  "normal_buffer_edit_spec.lua",
  "run_argv_spec.lua",
  "run_spec.lua",
  "spec_limit_spec.lua",
  "stop_child_spec.lua",
  "cross_run_shell_args_spec.lua",
  "spawn_env_spec.lua",
  "async_spec.lua",
  "shared_helpers_spec.lua",
  "async_walk_spec.lua",
  "collect_skip_spec.lua",
  "collect_opts_spec.lua",
  "collect_async_error_spec.lua",
  "collect_follow_spec.lua",
  "fs_fast_spec.lua",
  "fs_helper_ping_spec.lua",
  "fs_helper_exit_spec.lua",
  "fs_helper_workstation_spec.lua",
  "collect_gitignore_spec.lua",
  "async_map_limit_spec.lua",
  "async_all_spec.lua",
  "wslpath_spec.lua",
  "system_job_spec.lua",
  "async_double_resume_spec.lua",
  "system_job_chain_signal_spec.lua",
  "system_job_chain_start_spec.lua",
  "wait_until_throwing_spec.lua",
  "spawn_stream_throwing_line_spec.lua",
  "spawn_stream_drain_spec.lua",
  "scan_cached_latest_spec.lua",
  "scan_cached_latest_growth_spec.lua",
  "spawn_capture_drain_spec.lua",
  "spawn_drain_blocked_spec.lua",
  "system_job_kill_tree_spec.lua",
  "run_argv_taps_spec.lua",
  "system_info_spec.lua",
  "system_lines_spec.lua",
  "system_rpc_pipe_spec.lua",
  "ui_kit_spec.lua",
  "ui_kit_preview_command_spec.lua",
  "ui_kit_preview_buffer_spec.lua",
  "ui_kit_preview_gallery_spec.lua",
  "ui_kit_message_log_spec.lua",
  "ui_kit_history_spec.lua",
  "ui_kit_create_on_missing_spec.lua",
  "ui_kit_form_back_spec.lua",
  "ui_kit_sheet_spec.lua",
  "ui_kit_winfixbuf_spec.lua",
  "ui_kit_insert_chain_spec.lua",
  "ui_kit_insert_detour_spec.lua",
  "ui_kit_secret_traces_spec.lua",
  "ui_kit_oneline_spec.lua",
  "ui_kit_split_field_spec.lua",
  "ui_kit_close_mode_spec.lua",
  "ui_kit_picker_close_mode_spec.lua",
  "ui_kit_stacked_pickers_spec.lua",
  "ui_kit_layout_way_back_spec.lua",
  "ui_kit_prompt_keeps_cursor_spec.lua",
  "ui_kit_compare_focus_spec.lua",
  "ui_kit_foreign_prompt_spec.lua",
  "ui_kit_live_input_popup_spec.lua",
  "ui_kit_nul_spec.lua",
  "ui_kit_chip_scheme_retint_spec.lua",
  "ui_kit_ask_spec.lua",
  "ui_kit_ask_grace_spec.lua",
  "ui_kit_menu_zindex_spec.lua",
  "ui_kit_menu_border_spec.lua",
  "ui_kit_menu_action_spec.lua",
  "ui_kit_select_answer_spec.lua",
  "ui_kit_confirm_answers_spec.lua",
  "ui_kit_confirm_layout_spec.lua",
  "ui_kit_confirm_keys_spec.lua",
  "ui_kit_confirm_hotkeys_spec.lua",
  "ui_kit_confirm_cancel_key_spec.lua",
  "ui_kit_ask_modal_spec.lua",
  "ui_kit_audit_kit_spec.lua",
  "ui_kit_select_cancel_order_spec.lua",
  "ui_kit_select_marks_spec.lua",
  "ui_kit_newline_label_spec.lua",
  "ui_kit_prompt_default_spec.lua",
  "ui_kit_form_closed_spec.lua",
  "ui_kit_dialog_hook_spec.lua",
  "ui_kit_lazy_spec.lua",
  "window_close_on_focus_lost_spec.lua",
  "ui_dialog_spec.lua",
  "health_optional_spec.lua",
  "health_fzf_lua_spec.lua",
  "ui_kit_async_spec.lua",
  "ui_kit_viewer_keys_spec.lua",
  "ui_kit_viewer_help_spec.lua",
  "ui_kit_close_error_spec.lua",
  "ui_kit_open_in_write_spec.lua",
  "ui_kit_typed_ahead_write_spec.lua",
  "ui_kit_open_from_terminal_spec.lua",
  "ui_kit_status_tokens_spec.lua",
  "ui_kit_theme_scope_spec.lua",
  "ui_kit_conceal_spec.lua",
  "ui_kit_secret_buffer_spec.lua",
  "ui_kit_prompt_hooks_spec.lua",
  "ui_kit_path_completion_spec.lua",
  "ui_kit_input_arrow_completion_spec.lua",
  "ui_kit_marks_order_spec.lua",
  "ui_kit_sidebar_spec.lua",
  "ui_kit_sidebar_foreign_spec.lua",
  "icons_spec.lua",
  "ui_hl_persist_spec.lua",
  "ui_winhighlight_spec.lua",
  "copy_to_clipboard_spec.lua",
  "copy_to_clipboard_async_spec.lua",
  "copy_image_to_clipboard_spec.lua",
  "copy_html_to_clipboard_spec.lua",
  "markdown_html_spec.lua",
  "git_relative_path_nul_spec.lua",
  "markdown_link_cursor_brackets_spec.lua",
  "strings_url_under_cursor_spec.lua",
  "markdown_html_table_pipe_spec.lua",
  "markdown_html_fence_spec.lua",
  "ui_list_spec.lua",
  "statusline_spec.lua",
  "statusline_provider_spec.lua",
  "aggregator_defaults_spec.lua",
  "lua_helpers_spec.lua",
  "yaml_fidelity_spec.lua",
  "encode_numbers_spec.lua",
  "json_encode_shape_spec.lua",
  "time_parse_spec.lua",
  "logview_spec.lua",
  "logview_docker_spec.lua",
  "logview_views_spec.lua",
  "logview_view_spec.lua",
  "logview_follow_spec.lua",
  "time_presets_spec.lua",
  "memo_spec.lua",
  "patterns_result_spec.lua",
  "patterns_specification_spec.lua",
  "patterns_middleware_spec.lua",
  "patterns_circuit_breaker_spec.lua",
  "patterns_state_machine_spec.lua",
  "patterns_object_pool_spec.lua",
  "patterns_event_bus_spec.lua",
  "patterns_retry_backoff_spec.lua",
  "patterns_throttle_spec.lua",
  "patterns_detect_spec.lua",
  "patterns_detect_steps_spec.lua",
  "patterns_detect_link_spec.lua",
  "patterns_builder_spec.lua",
  "patterns_factory_method_spec.lua",
  "patterns_prototype_spec.lua",
  "patterns_singleton_spec.lua",
  "patterns_abstract_factory_spec.lua",
  "patterns_adapter_spec.lua",
  "patterns_bridge_spec.lua",
  "patterns_composite_spec.lua",
  "patterns_decorator_spec.lua",
  "patterns_facade_spec.lua",
  "patterns_flyweight_spec.lua",
  "patterns_chain_of_responsibility_spec.lua",
  "patterns_command_spec.lua",
  "patterns_interpreter_spec.lua",
  "patterns_iterator_spec.lua",
  "patterns_mediator_spec.lua",
  "patterns_state_spec.lua",
  "patterns_strategy_spec.lua",
  "patterns_template_method_spec.lua",
  "patterns_visitor_spec.lua",
  "patterns_dependency_injection_spec.lua",
  "patterns_repository_spec.lua",
  "patterns_reducer_spec.lua",
  "patterns_unit_of_work_spec.lua",
  "patterns_saga_spec.lua",
  "patterns_hardening_spec.lua",
  "patterns_rules_spec.lua",
  "functions_varargs_spec.lua",
  "progress_resolve_style_spec.lua",
  "nvim_helpers_spec.lua",
  "window_spec.lua",
  "window_open_named_scratch_spec.lua",
  "window_named_scratch_foreign_spec.lua",
  "window_is_border_spec.lua",
  "capture_event_once_spec.lua",
  "buffer_open_literal_spec.lua",
  "buffer_goto_file_spec.lua",
  "buffer_hold_spec.lua",
  "focus_helpers_spec.lua",
  "selection_spec.lua",
  "context_spec.lua",
  "strings_width_spec.lua",
  "time_diff_calc_spec.lua",
  "cache_spec.lua",
  "cache_disk_unreadable_spec.lua",
  "cache_invocation_spec.lua",
  "frecency_spec.lua",
  "frecency_two_instances_spec.lua",
  "cwd_spec.lua",
  "find_root_cache_chain_spec.lua",
  "find_root_marker_kinds_spec.lua",
  "find_upward_unc_spec.lua",
  "fs_path_joinpath_spec.lua",
  "unc_places_spec.lua",
  "project_store_spec.lua",
  "harvest_spec.lua",
  "mutate_spec.lua",
  "lock_spec.lua",
  "lock_script_path_spec.lua",
  "relative_rtp_paths_spec.lua",
  "neotree_watch_spec.lua",
  "watch_spec.lua",
  "composer_spec.lua",
  "composer_setup_spec.lua",
  "composer_help_spec.lua",
  "composer_quotes_spec.lua",
  "composer_modifiers_spec.lua",
  "composer_bang_spec.lua",
  "composer_did_you_mean_spec.lua",
  "composer_greedy_spec.lua",
  "composer_path_blank_spec.lua",
  "usrcmds_help_spec.lua",
  "telemetry_wrap_spec.lua",
  "git_spec.lua",
  "git_refs_spec.lua",
  "git_files_spec.lua",
  "git_files_head_spec.lua",
  "git_status_spec.lua",
  "git_show_spec.lua",
  "git_run_spec.lua",
  "git_log_spec.lua",
  "git_hash_describe_spec.lua",
  "git_checkout_spec.lua",
  "git_literal_path_spec.lua",
  "git_skip_worktree_spec.lua",
  "git_write_spec.lua",
  "git_session_env_spec.lua",
  "git_sync_spec.lua",
  "git_sync_cancel_spec.lua",
  "git_remote_spec.lua",
  "git_commit_ref_spec.lua",
  "git_safe_spec.lua",
  "git_safe_calls_spec.lua",
  "curl_spec.lua",
  "curl_cached_spec.lua",
  "net_github_spec.lua",
  "deps_spec.lua",
  "deps_project_spec.lua",
  "deps_pip_spec.lua",
  "deps_files_probe_spec.lua",
  "deps_spec_pkg_values_spec.lua",
  "deps_health_python_spec.lua",
  "contextmenu_spec.lua",
  "contextmenu_click_spec.lua",
  "contextmenu_catalog_spec.lua",
  "contextmenu_catalog_drift_spec.lua",
  "crossfeature_catalog_spec.lua",
  "require_installed_spec.lua",
  "is_subpath_spec.lua",
  "same_path_spec.lua",
  "fs_listing_spec.lua",
  "tree_spec.lua",
  "tree_gaps_spec.lua",
  "tree_registry_spec.lua",
  "mcp_spec.lua",
  "mcp_http_spec.lua",
  "mcp_server_spec.lua",
  "net_server_spec.lua",
  "net_server_async_spec.lua",
  "diffmode_spec.lua",
  "image_preview_cells_spec.lua",
  "image_preview_draw_spec.lua",
  "root_policy_spec.lua",
  "net_paginate_spec.lua",
  "trash_restore_spec.lua",
  "trash_names_spec.lua",
  "trash_recycle_bin_spec.lua",
  "no_globals_spec.lua",
  "to_absolute_spec.lua",
  "collapse_dots_spec.lua",
  "fs_literal_spec.lua",
  "fs_literal_dir_spec.lua",
  "fs_foreign_host_spec.lua",
  "fs_entry_key_spec.lua",
  "fs_moved_buffers_spec.lua",
  "fs_real_names_spec.lua",
  "fs_find_root_slow_spec.lua",
  "normkey_spec.lua",
  "small_helpers_spec.lua",
  "stdpath_config_root_spec.lua",
  "fs_roots_spec.lua",
  "expand_path_tilde_spec.lua",
  "cross_powershell_spec.lua",
  "cross_bash_spec.lua",
  "globbable_spec.lua",
  "glob_escape_spec.lua",
  "path_glob_spec.lua",
  "complete_path_spec.lua",
  "composer_path_literal_spec.lua",
  "complete_path_windows_spec.lua",
  "vregex_spec.lua",
  "range_spec.lua",
  "apply_edits_spec.lua",
  "checkpoint_spec.lua",
  "config_repo_file_spec.lua",
  "normalize_switch_group_spec.lua",
  "json_sanitize_spec.lua",
  "diff_word_ranges_spec.lua",
  "spawn_shell_spec.lua",
  "spawn_shell_refusal_spec.lua",
  "hooks_spec.lua",
  "fs_portable_spec.lua",
  "path_shorten_spec.lua",
  "resolve_lib_nvim_spec.lua",
  "relpath_spec.lua",
  "config_spec.lua",
  "parser_policy_declined_spec.lua",
  "config_merge_spec.lua",
  "config_schema_spec.lua",
  "config_new_spec.lua",
  "cross_executable_spec.lua",
  "cross_program_spec.lua",
  "planted_runners_spec.lua",
  "start_error_text_spec.lua",
  "planted_sites_spec.lua",
  "core_has_exec_spec.lua",
  "cross_detached_spec.lua",
  "cross_detached_register_spec.lua",
  "cross_stop_job_spec.lua",
  "cross_open_default_spec.lua",
  "cross_batch_argv_spec.lua",
  "cross_open_default_role_spec.lua",
  "system_opener_spec.lua",
  "fs_is_program_spec.lua",
  "fs_ask_program_spec.lua",
  "fs_ask_program_consent_spec.lua",
  "fs_ask_program_foreign_spec.lua",
  "fs_ask_program_file_uri_spec.lua",
  "fs_ask_program_url_prefix_spec.lua",
  "fs_ask_program_expand_spec.lua",
  "fs_ask_program_address_path_spec.lua",
  "cross_reveal_macos_spec.lua",
  "cross_reveal_explorer_spec.lua",
  "cross_reveal_bundle_spec.lua",
  "cross_env_spelling_spec.lua",
  "cross_reveal_policy_spec.lua",
  "cross_open_default_container_spec.lua",
  "cross_open_default_literal_spec.lua",
  "cross_open_default_names_spec.lua",
  "cross_is_wsl_spec.lua",
  "which_key_spec.lua",
  "json_canonical_spec.lua",
  "contract_errors_spec.lua",
  "fs_create_exclusive_spec.lua",
  "fs_quarantine_spec.lua",
  "fs_may_replace_spec.lua",
  "fs_json_write_spec.lua",
  "fs_write_to_file_atomic_spec.lua",
  "fs_write_atomic_cases_spec.lua",
  "fs_write_async_spec.lua",
  "fs_write_callers_spec.lua",
  "fs_copy_file_spec.lua",
  "mutate_excl_spec.lua",
  "mutate_respelling_spec.lua",
  "model_rule_spec.lua",
  "fs_etag_spec.lua",
  "fs_latest_file_spec.lua",
  "fs_path_repo_relative_spec.lua",
  "clipboard_image_spec.lua",
  "fs_with_lock_spec.lua",
  "contract_doc_spec.lua",
  "contract_api_spec.lua",
  "contract_ops_spec.lua",
  "contract_host_spec.lua",
  "cli_script_template_spec.lua",
  "check_consumers_spec.lua",
  "min_version_spec.lua",
  "action_pins_spec.lua",
  "terminal_host_osc_spec.lua",
  "shell_quote_spec.lua",
  "companion_launch_spec.lua",
  "companion_protocol_spec.lua",
  "companion_headless_spec.lua",
  "data_classes_spec.lua",
  "data_classes_cases_spec.lua",
  "run_select_spec.lua",
  "run_list_spec.lua",
  "uri_spec.lua",
  "aggregator_header_spec.lua",
  "aggregator_parity_spec.lua",
  "fs_jsonl_read_error_spec.lua",
  "fs_path_ensure_dir_spec.lua",
  "fs_scan_cached_cwd_spec.lua",
  "normalize_to_int_spec.lua",
  "tables_empty_input_spec.lua",
  "strings_count_lines_spec.lua",
  "strings_format_bytes_spec.lua",
  "numeral_alpha_infinite_spec.lua",
  "strings_hex_to_string_spec.lua",
  "context_current_handle_spec.lua",
  "insert_lines_spec.lua",
  "selection_multibyte_spec.lua",
  "selection_linewise_spec.lua",
  "safe_adjacent_buffer_spec.lua",
  "apply_edits_order_spec.lua",
}

--- Straight to stdout rather than through `print`.
---
--- `print` in a headless Neovim goes through the message area, and a spec that
--- opens a window forces a redraw that swallows the pending newline — two spec
--- results then run together on one line, which is exactly as confusing as it
--- sounds when a run is being read for a failure. A headless runner's output
--- is meant to be read by a person or a log, not rendered in a UI.
---@param s string
local function say(s)
  io.stdout:write(s, "\n")
  -- into a file the output is buffered: a run that is killed would lose what it had to say
  io.stdout:flush()
end

-- Spec files named on the command line run alone (`nvim ... -l TESTS/run.lua tree_spec.lua`): the
-- whole suite takes minutes, a change to one module is checked with its spec. A name is taken with or
-- without the `TESTS/` in front and the `.lua` or `_spec.lua` at the end; the order is the one of the
-- list above. A name that is no spec of the list ends the run with exit code 2 before anything ran.
local total = #specs
local asked = type(_G.arg) == "table" and _G.arg or {}
if #asked > 0 then
  local known, wanted, unknown = {}, {}, {}
  for _, name in ipairs(specs) do
    known[name] = true
  end
  for _, raw in ipairs(asked) do
    local name = tostring(raw):gsub("\\", "/"):gsub("^.*/", "")
    if not known[name] then
      name = name:gsub("%.lua$", "")
      name = known[name .. ".lua"] and (name .. ".lua") or (name .. "_spec.lua")
    end
    if known[name] then
      wanted[name] = true
    else
      unknown[#unknown + 1] = tostring(raw)
    end
  end
  if #unknown > 0 then
    say(("no spec of TESTS/run.lua: %s"):format(table.concat(unknown, ", ")))
    vim.cmd("cquit 2")
  end
  local chosen = {}
  for _, name in ipairs(specs) do
    if wanted[name] then
      chosen[#chosen + 1] = name
    end
  end
  specs = chosen
end

---One line for `testing stats` and the history of the machine (`testing record` of testing.nvim), which know only the
---runs of their own command line. Without testing.nvim beside this repository, with one that has no `record` yet,
---on CI and with `TESTING_METRICS=off` nothing happens; it says nothing and never changes the result of the run.
---@param verdict "green"|"red"
local function record(verdict)
  local env = outer_env
  if not vim.tbl_contains({ "", "0", "false" }, env.CI or "") or env.TESTING_METRICS == "off" then
    return
  end
  local roots = { vim.fs.dirname(outer_cwd) }
  if (env.REPOS_DIR or "") ~= "" then
    table.insert(roots, 1, env.REPOS_DIR)
  end
  for _, root in ipairs(roots) do
    local testing = root .. "/testing.nvim"
    if vim.uv.fs_stat(testing .. "/lua/testing/record.lua") then
      pcall(function()
        local head = vim
          .system({ "git", "rev-parse", "HEAD" }, { cwd = outer_cwd, text = true })
          :wait(10000)
        local sha = vim.trim(head.stdout or "")
        local cmd = {
          vim.v.progpath,
          "-n",
          "-i",
          "NONE",
          "--headless",
          "-u",
          "NONE",
          "-l",
          testing .. "/scripts/testing.lua",
          "record",
          "--verdict=" .. verdict,
          ("--duration=%.3f"):format((vim.uv.hrtime() - started) / 1e9),
        }
        if head.code == 0 and sha:match("^%x+$") then
          cmd[#cmd + 1] = "--sha=" .. sha
        end
        if #specs < total then
          cmd[#cmd + 1] = "--partial"
        end
        vim.system(cmd, { cwd = outer_cwd, env = env, clear_env = true, text = true }):wait(20000)
      end)
      return
    end
  end
end

-- Under CI (or with LIB_TESTS_PROGRESS=1) every spec is named before it runs, with the time and the free memory, and
-- has a time limit (its `@timeout file=`, else 300 s): a job that hangs says where. The limit ends the run only while a spec lets the event loop turn
-- (`vim.wait`, `:wait()`), which is where a spec waits; a call that blocks in C is left to the limit of the job.
local progress = not vim.tbl_contains({ "", "0", "false" }, outer_env.CI or "")
  or outer_env.LIB_TESTS_PROGRESS == "1"
local default_limit = tonumber(outer_env.LIB_TESTS_SPEC_TIMEOUT) or 300
-- loaded with the watchdog only: a copy of this runner alone (run_select_spec) starts without TESTS/support
local spec_limit = progress and dofile(dir .. "support/spec_limit.lua") or nil
local watchdog = progress and vim.uv.new_timer() or nil

local failed = {}
for _, name in ipairs(specs) do
  if watchdog then
    local f = io.open(dir .. name, "rb")
    local seconds = spec_limit(f and f:read("*a") or "", default_limit)
    if f then
      f:close()
    end
    say(
      ("run   %s  %s  %d MB free"):format(
        name,
        os.date("!%H:%M:%S"),
        math.floor(vim.uv.get_free_memory() / 1048576)
      )
    )
    vim.uv.update_time()
    watchdog:start(seconds * 1000, 0, function()
      say(("FAIL  %s\n      not over after %d s: the run ends here"):format(name, seconds))
      os.exit(124)
    end)
    watchdog:unref()
  end
  local run = dofile(dir .. name)
  local ok, err = pcall(run, H)
  H.run_after_spec()
  if watchdog then
    watchdog:stop()
  end
  if ok then
    say(("ok    %s"):format(name))
  else
    failed[#failed + 1] = name
    say(("FAIL  %s\n      %s"):format(name, tostring(err)))
  end
end

record(#failed > 0 and "red" or "green")

if #failed > 0 then
  say("\n" .. H.summary(failed))
  -- `cquit`, not `os.exit`: only a regular exit lets Neovim delete its per-instance temp
  -- directory, and every `tempname()` fixture of every spec lives in it -- `os.exit(1)` left
  -- all of them behind. Same exit code.
  vim.cmd("cquit 1")
end

if #specs < total then
  say(("\n%d of %d specs ran"):format(#specs, total))
end
say("\nLIB_TESTS_OK")
