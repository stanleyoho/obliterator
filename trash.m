#import <Foundation/Foundation.h>
#import <stdint.h>
#import <sys/stat.h>

static BOOL matchesScan(const char *path, const char *expected[]) {
    struct stat info;
    if (lstat(path, &info) != 0 || !S_ISREG(info.st_mode) || info.st_nlink != 1) return NO;
    int64_t modified = info.st_mtimespec.tv_sec * INT64_C(1000000000) + info.st_mtimespec.tv_nsec;
    int64_t changed = info.st_ctimespec.tv_sec * INT64_C(1000000000) + info.st_ctimespec.tv_nsec;
    return info.st_dev == strtoll(expected[0], NULL, 10)
        && info.st_ino == strtoull(expected[1], NULL, 10)
        && info.st_size == strtoll(expected[2], NULL, 10)
        && modified == strtoll(expected[3], NULL, 10)
        && changed == strtoll(expected[4], NULL, 10)
        && info.st_mode == strtoul(expected[5], NULL, 10)
        && info.st_nlink == strtoul(expected[6], NULL, 10)
        && info.st_flags == strtoul(expected[7], NULL, 10)
        && info.st_uid == strtoul(expected[8], NULL, 10)
        && info.st_gid == strtoul(expected[9], NULL, 10);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 12) return 2;
        NSFileManager *manager = NSFileManager.defaultManager;
        NSString *path = [manager stringWithFileSystemRepresentation:argv[1]
                                                              length:strlen(argv[1])];
        NSURL *source = [NSURL fileURLWithPath:path isDirectory:NO];
        NSURL *destination = nil;
        NSError *error = nil;
        if (!matchesScan(argv[1], &argv[2])) {
            fputs("檔案已變更，請重新掃描\n", stderr);
            return 1;
        }
        if (![manager trashItemAtURL:source resultingItemURL:&destination error:&error]) {
            fprintf(stderr, "%s\n", error.localizedDescription.UTF8String);
            return 1;
        }
        if (destination.fileSystemRepresentation) {
            fputs(destination.fileSystemRepresentation, stdout);
        }
        return 0;
    }
}
