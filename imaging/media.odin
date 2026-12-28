package imaging

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

Media_Kind :: enum { Unknown, Image, Video }

media_kind_by_ext :: proc(path: string) -> Media_Kind {
    ext := strings.to_lower(filepath.ext(path), context.temp_allocator)
    switch ext {
    case ".png", ".jpg", ".jpeg", ".gif", ".webp", ".bmp", ".avif", ".heic":
        return .Image
    case ".mp4", ".mkv", ".mov", ".avi", ".webm", ".flv", ".m4v", ".ts":
        return .Video
    }
    return .Unknown
}

write_file :: proc(str:string,fileName:string) {
  err := os.write_entire_file_from_string(fileName,str)
  if err != nil{
    fmt.println("Failed to write to file")
  }
}
