/* A benign stream-lifecycle contract check. Every input is an ordinary valid PNG.
 * Inspect detached-buffer state without dereferencing internal buffer pointers,
 * then decode all rows before read_end, as the OpenCV reader does.
 */
#include "pngpriv.h"
#include <stdio.h>
#include <string.h>

int main(int argc, char **argv)
{
    int index;
    unsigned failures = 0;
    if (argc != 4) return 3;
    printf("{\"libpngVersion\":\"%s\",\"rows\":[", png_get_libpng_ver(NULL));
    for (index = 1; index < argc; ++index)
    {
        FILE *file = fopen(argv[index], "rb");
        png_structp png = png_create_read_struct(PNG_LIBPNG_VER_STRING, NULL, NULL, NULL);
        png_infop info = png_create_info_struct(png);
        png_byte pixels[3] = {0,0,0};
        png_bytep rows[1] = { pixels };
        int next_in_null, avail_in_zero, next_out_null, avail_out_zero, detached;
        if (!file || !png || !info) return 4;
        if (setjmp(png_jmpbuf(png))) return 5;
        png_init_io(png, file);
        png_read_info(png, info);
        if (png_get_image_width(png,info)!=1 || png_get_image_height(png,info)!=1 ||
            png_get_bit_depth(png,info)!=8 || png_get_color_type(png,info)!=PNG_COLOR_TYPE_RGB || png->zowner != 0) return 6;
        next_in_null = png->zstream.next_in == NULL;
        avail_in_zero = png->zstream.avail_in == 0;
        next_out_null = png->zstream.next_out == NULL;
        avail_out_zero = png->zstream.avail_out == 0;
        detached = next_in_null && avail_in_zero && next_out_null && avail_out_zero;
        if (!detached) ++failures;
        png_read_update_info(png, info);
        png_read_image(png, rows);
        png_read_end(png, info);
        if (memcmp(pixels, "\x11\x22\x33", 3) != 0) return 7;
        printf("%s{\"case\":%d,\"inputPointerNull\":%s,\"inputCountZero\":%s,\"outputPointerNull\":%s,\"outputCountZero\":%s,\"detached\":%s,\"pixelsVerified\":true}",
            index > 1 ? "," : "", index, next_in_null?"true":"false",avail_in_zero?"true":"false",
            next_out_null?"true":"false",avail_out_zero?"true":"false",detached?"true":"false");
        png_destroy_read_struct(&png,&info,NULL);
        fclose(file);
    }
    printf("],\"lifecycleContractFailures\":%u,\"invalidInputUsed\":false,\"unsafeReadSequenceUsed\":false}\n", failures);
    return failures ? 2 : 0;
}
