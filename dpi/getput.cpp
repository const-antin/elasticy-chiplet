#include <stdio.h>
#include <stdint.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <sys/select.h>
#include <sys/stat.h>
#include <string.h>
#include <unordered_map>
#include <string>
#include <iostream>

static std::unordered_map<int, int> pipe_fd = std::unordered_map<int, int>();
static std::unordered_map<int, int> initialized = std::unordered_map<int, int>();
static std::unordered_map<int, std::string> component_type = std::unordered_map<int, std::string>();

extern "C" {

unsigned char pipe_send_idle(uint32_t id);

int wait_for_pipe(const char* pipe_name) {
    struct stat st;
    while (stat(pipe_name, &st) != 0) {
        printf("Waiting for creation of pipe %s", pipe_name);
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
    pipe_fd[id] = open(pipe_name, O_RDWR);  // Won't block, allows immediate writing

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

uint32_t next_element_is_data(uint32_t id) {
    printf("Running next_element_is_data for %d\n", id);
    if (!initialized[id]) return 0;
    uint32_t answer = 0;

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
    printf("Running pipe_get for %d\n", id);
    if (pipe_fd[id] != -1) {
        ssize_t bytes_read = read(pipe_fd[id], data, (size_in_bits + 7) / 8);
        if (bytes_read == (size_in_bits + 7) / 8) {
            // printf("Read from pipe %d: 0x%llx\n", id, (unsigned long long)*data);
            printf("Successully read pipe_get");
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
    printf("Running pipe_send_idle for %d\n", id);
    uint32_t prefix = 0;

    if (pipe_fd[id] != -1) {
        ssize_t bytes_written = write(pipe_fd[id], &prefix, sizeof(prefix));
        if (bytes_written == sizeof(prefix)) {
            // printf("Wrote idle to pipe %d\n", id);
            return 1;
        } else {
            printf("Did not write all idle data to pipe %d. Bytes written: %zd\n", id, bytes_written);
        }
    }
 
    return 0;
}

unsigned char pipe_put(uint64_t* data, uint32_t id, uint32_t size_in_bits) {
    printf("Running pipe_put for %d\n", id);
    uint32_t prefix = 1;

    if (pipe_fd[id] != -1) {
        ssize_t prefix_bytes_written = write(pipe_fd[id], &prefix, sizeof(prefix));
        if (prefix_bytes_written != sizeof(prefix)) {
            printf("Couldn't write prefix into pipeline.\n");
            return 0;
        }
        ssize_t bytes_written = write(pipe_fd[id], data, (size_in_bits + 7) / 8);
        if (bytes_written == (size_in_bits + 7) / 8) {
            // printf("Wrote to pipe %d: 0x%llx\n", id, (unsigned long long)*data);
            return 1;
        } else {
            printf("Did not write all data to pipe %d. Bytes written: %zd\n", id, bytes_written);
        }
    }
 
    return 0;
}

} // extern "C"