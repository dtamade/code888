#define FUSE_USE_VERSION 26
#include <fuse.h>
#include <string.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <sys/stat.h>

/* R192: a deliberately slow, large read-only corpus.
 * 3000 files, each read sleeps 10ms; FUSE runs single-threaded (-s), so a full
 * scan takes about 30s while a bounded search can return partial hits early. */
#define NFILES 3000
#define DELAY_US 10000

static int fs_getattr(const char *path, struct stat *st) {
  memset(st, 0, sizeof(*st));
  if (strcmp(path, "/") == 0) {
    st->st_mode = S_IFDIR | 0555;
    st->st_nlink = 2;
    return 0;
  }
  if (path[0] == '/' && path[1] == 'f') {
    int n = atoi(path + 2);
    if (n >= 0 && n < NFILES) {
      st->st_mode = S_IFREG | 0444;
      st->st_nlink = 1;
      st->st_size = 64;
      return 0;
    }
  }
  return -ENOENT;
}

static int fs_readdir(const char *path, void *buf, fuse_fill_dir_t filler,
                      off_t off, struct fuse_file_info *fi) {
  (void)off;
  (void)fi;
  if (strcmp(path, "/") != 0) return -ENOENT;
  filler(buf, ".", NULL, 0);
  filler(buf, "..", NULL, 0);
  char name[16];
  for (int i = 0; i < NFILES; i++) {
    snprintf(name, sizeof(name), "f%04d", i);
    filler(buf, name, NULL, 0);
  }
  return 0;
}

static int fs_open(const char *path, struct fuse_file_info *fi) {
  (void)fi;
  if (path[0] == '/' && path[1] == 'f') {
    int n = atoi(path + 2);
    if (n >= 0 && n < NFILES) return 0;
  }
  return -ENOENT;
}

static int fs_read(const char *path, char *buf, size_t size, off_t off,
                   struct fuse_file_info *fi) {
  (void)fi;
  int n = atoi(path + 2);
  char content[128];
  int len = snprintf(content, sizeof(content),
                     "header\nNEEDLE_%04d here\ntail\n", n);
  usleep(DELAY_US);
  if (off >= len) return 0;
  if (off + (off_t)size > len) size = len - off;
  memcpy(buf, content + off, size);
  return size;
}

static struct fuse_operations ops = {
    .getattr = fs_getattr,
    .readdir = fs_readdir,
    .open = fs_open,
    .read = fs_read,
};

int main(int argc, char **argv) {
  return fuse_main(argc, argv, &ops, NULL);
}
