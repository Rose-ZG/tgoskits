#include <errno.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <poll.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <termios.h>
#include <unistd.h>

struct iw_request {
    char ifname[16];
    union {
        uint32_t mode;
        struct {
            void *pointer;
            uint16_t length;
            uint16_t flags;
        } point;
    } data;
};

struct pmk_request {
    unsigned char reserved[36];
    uint16_t algorithm;
    uint16_t length;
    unsigned char key[32];
};

_Static_assert(sizeof(struct iw_request) == 32, "unexpected iwreq size");
_Static_assert(offsetof(struct iw_request, data.point.length) == 24,
               "unexpected iw_point layout");
_Static_assert(offsetof(struct pmk_request, algorithm) == 36,
               "unexpected iw_encode_ext algorithm offset");
_Static_assert(offsetof(struct pmk_request, key) == 40 &&
               sizeof(struct pmk_request) == 72, "unexpected iw_encode_ext layout");

static void wipe(void *p, size_t length)
{
    volatile unsigned char *bytes = p;
    while (length--) {
        *bytes++ = 0;
    }
}

static int hex_digit(unsigned char c)
{
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    return -1;
}

static int decode_pmk(const unsigned char *text, size_t length, unsigned char key[32])
{
    if (length != 65 || text[64] != '\n') return -1;
    for (size_t i = 0; i < 32; i++) {
        int high = hex_digit(text[2 * i]);
        int low = hex_digit(text[2 * i + 1]);
        if (high < 0 || low < 0) return -1;
        key[i] = (unsigned char)(16 * high + low);
    }
    return 0;
}

static int read_pmk(unsigned char key[32])
{
    struct termios original, hidden;
    struct pollfd input = { .fd = STDIN_FILENO, .events = POLLIN };
    unsigned char line[66];
    ssize_t length = -1;
    if (tcgetattr(STDIN_FILENO, &original) < 0) return -1;
    hidden = original;
    hidden.c_lflag &= ~(ECHO | ECHONL | ISIG);
    hidden.c_lflag |= ICANON;
    if (tcsetattr(STDIN_FILENO, TCSAFLUSH, &hidden) < 0) return -1;
    puts("AKA_PMK_READY");
    fflush(stdout);
    if (poll(&input, 1, 45 * 1000) == 1 && (input.revents & POLLIN)) {
        length = read(STDIN_FILENO, line, sizeof(line));
    }
    int restored = tcsetattr(STDIN_FILENO, TCSAFLUSH, &original);
    int result = restored == 0 && length >= 0
        ? decode_pmk(line, (size_t)length, key) : -1;
    wipe(line, sizeof(line));
    return result;
}

static int request(int fd, unsigned long command, const char *step,
                   struct iw_request *value)
{
    if (ioctl(fd, command, value) == 0) return 0;
    fprintf(stderr, "AKA_WIFI_FAIL %s errno=%d\n", step, errno);
    return -1;
}

int main(int argc, char **argv)
{
    struct pmk_request pmk = { .algorithm = 4, .length = 32 };
    if (argc == 2 && strcmp(argv[1], "--self-test") == 0) {
        const unsigned char vector[] =
            "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f\n";
        if (decode_pmk(vector, sizeof(vector) - 1, pmk.key) != 0) return 1;
        for (size_t i = 0; i < sizeof(pmk.key); i++) {
            if (pmk.key[i] != i) return 1;
        }
        if (decode_pmk(vector, sizeof(vector) - 2, pmk.key) == 0) return 1;
        puts("AKA_WIFI_SELF_TEST_OK");
        return 0;
    }
    if (argc != 2 || strlen(argv[1]) == 0 || strlen(argv[1]) > 32) {
        fputs("AKA_WIFI_FAIL invalid SSID length\n", stderr);
        return 2;
    }
    if (read_pmk(pmk.key) != 0) {
        wipe(&pmk, sizeof(pmk));
        fputs("AKA_WIFI_FAIL credential input\n", stderr);
        return 2;
    }
    int fd = socket(AF_INET, SOCK_DGRAM | SOCK_CLOEXEC, 0);
    if (fd < 0) {
        wipe(&pmk, sizeof(pmk));
        perror("AKA_WIFI_FAIL socket");
        return 1;
    }
    struct iw_request mode = { .ifname = "wlan0", .data.mode = 2 };
    struct iw_request essid = { .ifname = "wlan0", .data.point = {
        .pointer = argv[1], .length = (uint16_t)strlen(argv[1]), .flags = 1
    } };
    struct iw_request key = { .ifname = "wlan0", .data.point = {
        .pointer = &pmk, .length = sizeof(pmk)
    } };
    struct iw_request commit = { .ifname = "wlan0" };
    int result = request(fd, 0x8b06, "mode", &mode)
        || request(fd, 0x8b1a, "SSID", &essid)
        || request(fd, 0x8b34, "PMK", &key)
        || request(fd, 0x8b00, "commit", &commit);
    wipe(&pmk, sizeof(pmk));
    close(fd);
    if (result != 0) return 1;
    puts("AKA_WIFI_OK");
    return 0;
}
