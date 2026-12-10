import argparse

def main(filename, out):
    lines = []
    with open(filename, 'r') as file:
        lines = file.readlines()

    commands = []
    current_command = []
    open_parens = 0

    for line in lines:
        stripped_line = line.strip()
        if stripped_line:
            current_command.append(line)
            open_parens += stripped_line.count("(") - stripped_line.count(")")
            if open_parens == 0:
                commands.append(''.join(current_command))
                current_command = []
    
    for command in commands:
        if ".add_child" in command: 

            # Zip nodes           
            if "zip::Zip::new" in command:
                command = command.replace("zip::Zip::new", " ")
                c = command.split("(")
                c = c[-1].replace(")", "").replace(";", "").strip()
                c = c.split(", ")
                command = "graph.add_zip_node(%s, %s, %s);" % (c[0], c[1], c[2])

            # repeat ref nodes           
            if "repeat::RepeatRef::new" in command:
                command = command.replace("repeat::RepeatRef::new", " ")
                c = command.split("(")
                c = c[-1].replace(")", "").replace(";", "").strip()
                c = c.split(", ")
                command = "graph.add_repeat_ref_node(%s, %s, %s);" % (c[0], c[1], c[2])
            
            print(command.strip())
            print("--------------------")
                
    

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description='Process a filename.')
    parser.add_argument('in_filename', type=str, help='The name of the file to process')
    parser.add_argument('out_filename', type=str, help='The name of the file to process')
    args = parser.parse_args()
    main(args.in_filename, args.out_filename)