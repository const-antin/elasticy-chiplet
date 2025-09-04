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

static std::unordered_map<int, int> pipe_fd = std::unordered_map<int, int>();
static std::unordered_map<int, int> initialized = std::unordered_map<int, int>();
static std::unordered_map<int, std::string> component_type = std::unordered_map<int, std::string>();

extern "C" {

// Helper function to create a named pipe if it doesn't exist
int create_pipe_if_needed(const char* pipe_name) {
    struct stat st;
    if (stat(pipe_name, &st) != 0) {
        if (mkfifo(pipe_name, 0666) != 0) {
            perror("mkfifo failed");
            return -1;
        }
        printf("Created pipe: %s\n", pipe_name);
    }
    return 0;
}

// Set component type (call this before any pipe operations)
void set_component_type(const char* type, uint32_t id) {
    std::string type_str = type;
    component_type[id] = type_str;
    printf("Component %d type set to: %s\n", id, type);
}

int init_pipes(uint32_t id) {
    if (initialized[id]) return 0;
    
    // Create a single pipe with ID-specific name
    char pipe_name[256];
    snprintf(pipe_name, sizeof(pipe_name), "pipe_%d", id);
    
    if (create_pipe_if_needed(pipe_name) != 0) {
        return -1;
    }
    
    // Open pipe based on component type
    if (strstr(component_type[id].c_str(), "producer") != NULL) {
        printf("Opening pipe %s for writing\n", pipe_name);
        pipe_fd[id] = open(pipe_name, O_WRONLY | O_NONBLOCK);
    } else if (strstr(component_type[id].c_str(), "consumer") != NULL) {
        printf("Opening pipe %s for reading\n", pipe_name);
        pipe_fd[id] = open(pipe_name, O_RDONLY | O_NONBLOCK);
    } else {
        printf("Unknown component type for id %d: %s\n", id, component_type[id].c_str());
        return -1;
    }
    
    if (pipe_fd[id] == -1) {
        perror("Failed to open pipe");
        return -1;
    }
    
    initialized[id] = 1;
    printf("Pipe %d initialized: fd=%d\n", id, pipe_fd[id]);
    return 0;
}

unsigned char pipe_can_get(uint32_t id) {
    if (!initialized[id]) {
        if (component_type[id].empty()) {
            set_component_type("consumer", id); // Default assumption
        }
        if (init_pipes(id) != 0) {
            return 0;
        }
    }
    
    // Producers can't read
    if (strstr(component_type[id].c_str(), "producer") != NULL) {
        return 0;
    }
    
    fd_set readfds;
    FD_ZERO(&readfds);
    FD_SET(pipe_fd[id], &readfds);
    
    struct timeval timeout = {0, 0};
    int result = select(pipe_fd[id] + 1, &readfds, NULL, NULL, &timeout);
    return (result > 0 && FD_ISSET(pipe_fd[id], &readfds)) ? 1 : 0;
}

unsigned char pipe_can_put(uint32_t id) {
    if (!initialized[id]) {
        if (component_type[id].empty()) {
            set_component_type("producer", id); // Default assumption
        }
        if (init_pipes(id) != 0) {
            return 0;
        }
    }
    
    // Consumers can't write
    if (strstr(component_type[id].c_str(), "consumer") != NULL) {
        return 0;
    }
    
    fd_set writefds;
    FD_ZERO(&writefds);
    FD_SET(pipe_fd[id], &writefds);
    
    struct timeval timeout = {0, 0};
    int result = select(pipe_fd[id] + 1, NULL, &writefds, NULL, &timeout);
    return (result > 0 && FD_ISSET(pipe_fd[id], &writefds)) ? 1 : 0;
}

void pipe_get(uint64_t* data, uint32_t id, uint32_t size_in_bits) {
    if (pipe_fd[id] != -1) {
        ssize_t bytes_read = read(pipe_fd[id], data, (size_in_bits + 7) / 8);
        if (bytes_read == (size_in_bits + 7) / 8) {
            printf("Read from pipe %d: 0x%llx\n", id, (unsigned long long)*data);
            return;
        }
    }
    // If read fails or no data available, zero out the data
    *data = 0;
    return;
}

unsigned char pipe_put(uint64_t* data, uint32_t id, uint32_t size_in_bits) {
    if (pipe_fd[id] != -1) {
        ssize_t bytes_written = write(pipe_fd[id], data, (size_in_bits + 7) / 8);
        if (bytes_written == (size_in_bits + 7) / 8) {
            printf("Wrote to pipe %d: 0x%llx\n", id, (unsigned long long)*data);
            return 1;
        } else {
            printf("Did not write all data to pipe %d. Bytes written: %ld\n", id, bytes_written);
        }
    }
 
    return 0;
}

} // extern "C"