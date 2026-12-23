#ifndef CHEVRON7_PDF_H
#define CHEVRON7_PDF_H
#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    C7PDFSuccess = 0, C7PDFInvalid = 1, C7PDFProtected = 2,
    C7PDFSignedOrForm = 3, C7PDFActive = 4, C7PDFLimit = 5,
    C7PDFCapacity = 32768
};

enum { C7PDFSingle = 0, C7PDFMayAppend = 1, C7PDFInspect = 2 };

typedef struct {
    size_t page, width, height, count;
    const uint8_t *alpha;
    double a, b, c, d, x, y;
    uint8_t red, green, blue;
} C7Ink;

// Read-only source. On success, the caller owns the malloc-allocated suffix.
// Inspection returns only the page count, without building any revision.
// gapOffset points at the opening '<' in the suffix, excluding the source.
int C7PreparePDF(const uint8_t *source, size_t count, const char *utc, const C7Ink *ink,
                 int mode, uint8_t **suffix, size_t *length, size_t *gapOffset,
                 size_t *priorSignatures, size_t *pageCount);
#ifdef __cplusplus
}
#endif
#endif
