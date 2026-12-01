// SPDX-License-Identifier: LGPL-2.1-or-later

#include "osd_state.h"

void osd_init_backend(struct osd_state *osd) {}
void osd_destroy_backend(struct osd_state *osd) {}

void osd_get_function_sym(char *buffer, size_t size, int function)
{
    if (size)
        buffer[0] = '\0';
}

void osd_get_text_size(struct osd_state *osd, int *height, int *font_height)
{
    if (height)
        *height = 0;
    if (font_height)
        *font_height = 0;
}

void osd_set_external(struct osd_state *osd, struct osd_external_ass *overlay) {}
void osd_set_external_remove_owner(struct osd_state *osd, void *owner) {}

struct sub_bitmaps *osd_object_get_bitmaps(struct osd_state *osd,
                                          struct osd_object *object, int format)
{
    return NULL;
}
