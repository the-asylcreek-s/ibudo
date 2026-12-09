// Connects to the Unix socket in argv[1], sends one request line and waits for a one-byte reply.
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

int main(int argc, char **argv) {
 if (argc != 2) return 2;
 struct sockaddr_un addr = { .sun_family = AF_UNIX };
 if (strlen(argv[1]) >= sizeof(addr.sun_path)) return 2;
 strcpy(addr.sun_path, argv[1]);
 int fd = socket(AF_UNIX, SOCK_STREAM, 0);
 if (fd < 0 || connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) return 1;
 char ack;
 if (write(fd, "{}\n", 3) != 3 || read(fd, &ack, 1) != 1) return 1;
 return 0;
}
