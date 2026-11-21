// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/* min_test.c — minimal NBF test to find the segfault */
#include "nc_nbf.h"
#include <stdio.h>
#include <string.h>
#include <stdlib.h>

int main(void) {
    fprintf(stderr, "1. begin\n");
    int64_t b = nbf_begin();

    fprintf(stderr, "2. make str\n");
    int64_t name_val = nbf_make_str("NoodleDB");
    fprintf(stderr, "   name_val handle = %lld\n", (long long)name_val);

    int64_t ver_val = nbf_make_int(42);

    fprintf(stderr, "3. begin object\n");
    int64_t obj = nbf_begin_object();
    fprintf(stderr, "   obj handle = %lld\n", (long long)obj);

    fprintf(stderr, "4. add fields\n");
    nbf_object_add(obj, "name", name_val);
    nbf_object_add(obj, "version", ver_val);

    fprintf(stderr, "5. set root\n");
    nbf_set_root(b, obj);

    fprintf(stderr, "6. serialize\n");
    int64_t sz;
    const uint8_t *buf = nbf_end(b, &sz);
    fprintf(stderr, "   buf=%p sz=%lld\n", (void*)buf, (long long)sz);
    if (!buf) { fprintf(stderr, "FAILED: null buf\n"); return 1; }

    fprintf(stderr, "7. magic: %c%c%c%c\n", buf[0], buf[1], buf[2], buf[3]);
    fprintf(stderr, "   root_off: %u\n", *(uint32_t*)(buf+8));
    fprintf(stderr, "   total_sz: %u\n", *(uint32_t*)(buf+12));

    fprintf(stderr, "8. open for read\n");
    int64_t r = nbf_open(buf, sz);
    fprintf(stderr, "   reader handle (root offset) = %lld\n", (long long)r);
    if (!r) { fprintf(stderr, "FAILED: open returned 0\n"); return 1; }

    fprintf(stderr, "9. type at root: 0x%02x (expect 0x08=object)\n", nbf_type(r));

    fprintf(stderr, "10. obj_get 'name'\n");
    int64_t name_handle = nbf_obj_get(r, "name");
    fprintf(stderr, "    name_handle = %lld\n", (long long)name_handle);
    fprintf(stderr, "    type at name_handle: 0x%02x (expect 0x05=string)\n", nbf_type(name_handle));

    fprintf(stderr, "11. get_str\n");
    const char *name = nbf_get_str(name_handle, NULL);
    fprintf(stderr, "    name = %p\n", (void*)name);
    if (name) fprintf(stderr, "    name = '%s'\n", name);
    else fprintf(stderr, "    name = NULL\n");

    fprintf(stderr, "12. obj_get_int 'version'\n");
    int64_t ver = nbf_obj_get_int(r, "version");
    fprintf(stderr, "    version = %lld\n", (long long)ver);

    fprintf(stderr, "DONE\n");
    nbf_close(r);
    free((void*)buf);
    return 0;
}
