#pragma once
#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>

typedef struct Handle Handle;

Handle *lc_new(const char *store_path);
void lc_free_handle(Handle *h);
size_t lc_rescan(Handle *h);
char *lc_search(Handle *h, const char *query, size_t limit);
char *lc_search_all(Handle *h, const char *query, size_t limit);
char *lc_index_roots(void);
size_t lc_index_scan(Handle *h, const char *root);
char *lc_index_status(Handle *h);
size_t lc_index_rescan(Handle *h, const char *root, const char *changed_json);
void lc_browse_read(const char *dir);
char *lc_browse(const char *dir, const char *query, size_t limit);
void lc_learn(Handle *h, const char *query, const char *path);
uint32_t lc_uses(Handle *h, const char *query, const char *path);
void lc_set_alias(Handle *h, const char *alias, const char *path);
void lc_forget(Handle *h);
char *lc_warning(Handle *h);
void lc_set_index_roots(const char *roots_json);
void lc_index_drop(Handle *h, const char *root);
void lc_set_skip_hidden(bool skip);
char *lc_learning_stats(Handle *h, size_t top);
void lc_set_learning(Handle *h, bool on);
void lc_prune(Handle *h, uint32_t days);
void lc_forget_abbreviation(Handle *h, const char *abbrev);
void lc_forget_item(Handle *h, const char *path);
void lc_forget_learning(Handle *h);
char *lc_aliases(Handle *h);
void lc_remove_alias(Handle *h, const char *alias);
void lc_free(char *p);
char *lc_theme_resolve(const char *id, const char *user_dir);
char *lc_theme_list(const char *user_dir);

typedef struct PluginHandle PluginHandle;

PluginHandle *lp_new(const char *user_dir);
void lp_free_handle(PluginHandle *h);
char *lp_search(PluginHandle *h, const char *query);
char *lp_warnings(PluginHandle *h);
char *lp_list(PluginHandle *h);
char *lp_inspect(const char *dir);
void lp_reload(PluginHandle *h);
void lp_set_disabled(PluginHandle *h, const char *names_json);
