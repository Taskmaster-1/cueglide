use resvg::{tiny_skia, usvg};

fn main() {
    let path = std::path::Path::new("target/Cueglide.iconset");
    std::fs::create_dir_all(path).unwrap();
    let svg =
        usvg::Tree::from_str(include_str!("../native/Cueglide.svg"), &Default::default()).unwrap();
    for points in [16, 32, 128, 256, 512] {
        for (suffix, pixels) in [("", points), ("@2x", 2 * points)] {
            let mut image = tiny_skia::Pixmap::new(pixels, pixels).unwrap();
            let ratio = pixels as f32 / svg.size().width();
            resvg::render(
                &svg,
                tiny_skia::Transform::from_scale(ratio, ratio),
                &mut image.as_mut(),
            );
            image
                .save_png(path.join(format!("icon_{points}x{points}{suffix}.png")))
                .unwrap();
        }
    }
}
