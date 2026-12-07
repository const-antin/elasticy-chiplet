use std::collections::HashMap;
// Each DOT node has one header and a possibly multi-line quoted label.
// Find headers once, then copy text and insert styles in forward order.
pub fn style_nodes(dot: &str, styles: &HashMap<usize, String>) -> String {
    let mut out = String::with_capacity(dot.len() + styles.len() * 60);
    let mut copied = 0;
    for (mark, _) in dot.match_indices(" [label=") {
        let line = dot[..mark].rfind('\n').map_or(0, |p| p+1);
        let Some(id) = dot[line..mark].strip_prefix("  ").and_then(|v|v.parse::<usize>().ok()) else {continue;};
        let Some(style) = styles.get(&id) else {continue;};
        let Some(end) = dot[mark..].find("\"];") else {continue;};
        let insertion = mark + end + 1;
        if insertion < copied {continue;}
        out.push_str(&dot[copied..insertion]);out.push_str(style);copied=insertion;
    }
    out.push_str(&dot[copied..]);out
}
#[cfg(test)] mod tests {
 use super::*;
 #[test] fn matches_old_inserts_for_multiline_labels_and_edges() {
  for count in [1,7,1000] {
   let mut dot=String::from("digraph G {\n");let mut styles=HashMap::new();
   for i in 0..count {dot.push_str(&format!("  {i} [label=\"node {i}\nvalue\"] ;\n").replace("] ;", "];"));styles.insert(i,format!(", style=filled, fillcolor=\"#{i:06X}\", penwidth=2"));}
   dot.push_str("  0 -> 1 [label=\"edge\"];\n}\n");
   let mut old=dot.clone();for (id,style) in &styles {let start=old.find(&format!("  {id} [label=")).unwrap();let end=start+old[start..].find("\"];").unwrap()+1;old.insert_str(end,style);}
   assert_eq!(style_nodes(&dot,&styles),old);
  }
 }
}
