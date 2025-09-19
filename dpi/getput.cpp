#include <stdio.h>
#include <stdint.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <sys/select.h>
#include <sys/stat.h>
#include <string.h>
#include <poll.h>
#include <unordered_map>
#include <string>
#include <iostream>
#include <sys/uio.h>

static std::unordered_map<int, int> pipe_fd = std::unordered_map<int, int>();
static std::unordered_map<int, int> initialized = std::unordered_map<int, int>();
static std::unordered_map<int, std::string> component_type = std::unordered_map<int, std::string>();

extern "C" {

unsigned char pipe_send_idle(uint32_t id);

int wait_for_pipe(const char* pipe_name) {
    struct stat st;
    
    printf("Waiting for creation of pipe %s", pipe_name);
    while (stat(pipe_name, &st) != 0) {
        
    }
    printf("Created pipe %s", pipe_name);

    // Verify it's actually a FIFO
    if (stat(pipe_name, &st) == 0) {
        if (S_ISFIFO(st.st_mode)) {
            printf("Confirmed %s is a valid FIFO\n", pipe_name);
        } else {
            printf("ERROR: %s exists but is not a FIFO!\n", pipe_name);
            return -1;
        }
    }
    
    return 0;
}

// Helper function to create a named pipe if it doesn't exist
int create_pipe_if_needed(const char* pipe_name) {
    struct stat st;
    if (stat(pipe_name, &st) != 0) {
        printf("Pipe %s doesn't exist, creating it...\n", pipe_name);
        if (mkfifo(pipe_name, 0666) != 0) {
            perror("mkfifo failed");
            return -1;
        }
        printf("Successfully created pipe: %s\n", pipe_name);
    } else {
        printf("Pipe %s already exists\n", pipe_name);
    }
    
    // Verify it's actually a FIFO
    if (stat(pipe_name, &st) == 0) {
        if (S_ISFIFO(st.st_mode)) {
            printf("Confirmed %s is a valid FIFO\n", pipe_name);
        } else {
            printf("ERROR: %s exists but is not a FIFO!\n", pipe_name);
            return -1;
        }
    }
    
    return 0;
}

// Set component type (call this before any pipe operations)
void set_component_type(const char* type, uint32_t id) {
    std::string type_str = type;
    component_type[id] = type_str;
    printf("Component %d type set to: %s\n", id, type);
}

int init_write(uint32_t id) {
    if (initialized[id]) return 0;
    
    // Create a single pipe with ID-specific name
    char pipe_name[256];
    snprintf(pipe_name, sizeof(pipe_name), "pipe_%d", id);

    if (create_pipe_if_needed(pipe_name) != 0) {
        return -1;
    }

    printf("Opening pipe %s for read/write (writer)\n", pipe_name);
    pipe_fd[id] = open(pipe_name, O_RDWR | O_NONBLOCK);  // Won't block, allows immediate writing

    if (pipe_fd[id] == -1) {
        perror("Failed to open pipe");
        return -1;
    }
    
    initialized[id] = 1;

    pipe_send_idle(id); 
    printf("Pipe %d [write] initialized and sent idle: fd=%d\n", id, pipe_fd[id]);
    
    return 0;
}

int init_read(uint32_t id) {
    if (initialized[id]) return 0;
    
    // Create a single pipe with ID-specific name
    char pipe_name[256];
    snprintf(pipe_name, sizeof(pipe_name), "pipe_%d", id);

    if (wait_for_pipe(pipe_name) != 0) {
        return -1;
    }

    printf("Opening pipe %s for reading (blocking)\n", pipe_name);
    pipe_fd[id] = open(pipe_name, O_RDONLY);  // Blocking reads
    
    if (pipe_fd[id] == -1) {
        perror("Failed to open pipe");
        return -1;
    }
    
    initialized[id] = 1;
    printf("Pipe %d [read] initialized: fd=%d\n", id, pipe_fd[id]);
    return 0;
}

ssize_t read_full(int fd, void *buf, size_t count) {
    char *ptr = (char *)buf;
    size_t bytes_remaining = count;
    
    while (bytes_remaining > 0) {
        ssize_t bytes_read = read(fd, ptr, bytes_remaining);
        
        if (bytes_read > 0) {
            // Successfully read some bytes
            ptr += bytes_read;
            bytes_remaining -= bytes_read;
        } else if (bytes_read == 0) {
            // EOF - pipe closed by writer
            return count - bytes_remaining; // Return how many bytes we actually got
        } else if (bytes_read == -1) {
            if (errno == EINTR) {
                // Interrupted by signal, retry
                continue;
            } else {
                // Real error
                return -1;
            }
        }
    }
    
    return count; // Successfully read all requested bytes
}

int32_t next_element_is_data(uint32_t id) {
    // printf("Running next_element_is_data for %d\n", id);
    if (!initialized[id]) return 0;
    int32_t answer = 0;

    if (pipe_fd[id] != -1) {
        ssize_t bytes_read = read_full(pipe_fd[id], &answer, sizeof(answer));
        if (bytes_read == sizeof(answer)) {
            // printf("Read prefix from pipe %d: %u\n", id, answer);
            return answer;  // Returns 1 if data follows, 0 if idle
        } else if (bytes_read == 0) {
            printf("Pipe %d closed by writer\n", id);
            return -1;
        } else if (bytes_read == -1) {
            perror("read error");
            return 0;
        } else {
            printf("Partial read from pipe %d: got %zd bytes, expected %zu\n", 
                   id, bytes_read, sizeof(answer));
            return 0;
        }
    }
    printf("Invalid pipe fd for id %d\n", id);
    return 0;
}

void pipe_get(uint64_t* data, uint32_t id, uint32_t size_in_bits) {
    // printf("Running pipe_get for %d which has fd %d\n", id, pipe_fd[id]);
    if (pipe_fd[id] != -1) {
        ssize_t bytes_read = read_full(pipe_fd[id], data, (size_in_bits + 7) / 8);
        if (bytes_read == (size_in_bits + 7) / 8) {
            // printf("Read from pipe %d: 0x%llx\n", id, (unsigned long long)*data);
            // printf("Successully read pipe_get");
            return;
        }
    }
    // If read fails or no data available, zero out the data
    *data = 0;
    printf("Failed running pipe_get\n");
    return;
}

/// Sender has to invoke either pipe_put or pipe_send_idle each cycle.
unsigned char pipe_send_idle(uint32_t id) {
    // printf("Running pipe_send_idle for %d\n", id);
    uint32_t prefix = 0;

    if (pipe_fd[id] != -1) {
        ssize_t total_written = 0;
        const char *data_ptr = (const char *)&prefix;
        size_t data_size = sizeof(prefix);

        while (total_written < data_size) {
            ssize_t bytes_written = write(pipe_fd[id], data_ptr + total_written, data_size - total_written);
            if (bytes_written > 0) {
                total_written += bytes_written;
            } else if (bytes_written == -1 && errno != EINTR) {
                // perror("write failed");
                break;  // stop on unrecoverable error
            }
            // optional: small sleep to avoid busy waiting
            // usleep(1000);
        }

        if (total_written == data_size) {
            // printf("Wrote idle to pipe %d\n", id);
            return 1;
        } else {
            // printf("Did not write all idle data to pipe %d. Bytes written: %zd\n", id, total_written);
        }
    }
 
    return 0;
}

unsigned char pipe_put(const void* data, uint32_t id, uint32_t size_in_bits) {
    if (pipe_fd[id] == -1) return 2; // pipe not open

    uint32_t prefix = 1;
    size_t data_size = (size_in_bits + 7) / 8;
    size_t total_size = sizeof(prefix) + data_size;

    void *buffer = malloc(total_size);
    if (!buffer) return 0; // allocation failed

    memcpy(buffer, &prefix, sizeof(prefix));
    memcpy(buffer + sizeof(prefix), data, data_size);

    // wait up to 50 µs for pipe to become writable
    struct pollfd pfd = { .fd = pipe_fd[id], .events = POLLOUT };
    struct timespec ts = { .tv_sec = 0, .tv_nsec = 50 * 1000 }; // 50 us

    int ret = ppoll(&pfd, 1, &ts, NULL);
    if (ret > 0 && (pfd.revents & POLLOUT)) {
        ssize_t n = write(pipe_fd[id], buffer, total_size);
        free(buffer);

        if (n == (ssize_t)total_size) {
            return 1;              // success
        } else if (n == -1 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            return 2; // capacity/full
        } else {
            perror("pipe_put write failed");
            return 0; // other write error / short write
        }
    } else if (ret == 0) {
        free(buffer);
        return 2; // timeout → treat as full
    } else {
        perror("ppoll failed");
        free(buffer);
        return 0; // ppoll error
    }
}

} // extern "C"