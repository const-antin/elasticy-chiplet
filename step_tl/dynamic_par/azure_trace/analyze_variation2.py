import pandas as pd
import numpy as np


def analyze_context_tokens_std(input_file, output_file, batch_size):
    """
    Analyzes ContextTokens column and calculates standard deviations
    for non-overlapping batches of the given size.
    Also computes Q1, Q2 (median), and Q3 of the range_std_dev across all batches.
    """

    # Read the CSV file
    df = pd.read_csv(input_file)

    # Calculate standard deviation and median of entire ContextTokens column
    overall_std = df["ContextTokens"].std()
    overall_median = df["ContextTokens"].median()

    # Prepare results list
    results = []

    # Generate non-overlapping batches
    # Starting indices: 0, batch_size, 2*batch_size, ... (0-based indexing)
    num_complete_batches = len(df) // batch_size

    for batch_idx in range(num_complete_batches):
        start_idx = batch_idx * batch_size
        end_idx = start_idx + batch_size

        # Extract the range (0-based indexing)
        range_data = df["ContextTokens"].iloc[start_idx:end_idx]

        # Calculate standard deviation for this range
        range_std = range_data.std()

        # Store the result (using 1-based indexing for display)
        results.append(
            {
                "overall_std_dev": overall_std,
                "overall_median": overall_median,
                "start_idx": start_idx + 1,  # 1-based for display
                "end_idx": end_idx,  # 1-based (inclusive)
                "range_std_dev": range_std,
            }
        )

    # Create DataFrame from results
    results_df = pd.DataFrame(results)

    # Calculate Q1, Q2 (median), Q3 of range_std_dev
    range_std_values = results_df["range_std_dev"]
    q1 = range_std_values.quantile(0.25)
    q2 = range_std_values.quantile(0.50)  # median
    q3 = range_std_values.quantile(0.75)

    # Add quartile columns to results
    results_df["range_std_q1"] = q1
    results_df["range_std_q2"] = q2
    results_df["range_std_q3"] = q3

    # Save to CSV
    results_df.to_csv(output_file, index=False)

    print(f"Analysis complete!")
    print(f"Overall standard deviation of ContextTokens: {overall_std:.4f}")
    print(f"Overall median of ContextTokens: {overall_median:.4f}")
    print(f"Generated {len(results)} non-overlapping batch calculations")
    print(f"Range std_dev quartiles - Q1: {q1:.4f}, Q2: {q2:.4f}, Q3: {q3:.4f}")
    print(f"Results saved to: {output_file}")

    return results_df


# Usage example
if __name__ == "__main__":
    # Replace 'input.csv' and 'output.csv' with your actual file names
    input_filename = "/home/ginasohn/step_tl/dynamic_par/azure_trace/AzureLLMInferenceTrace_conv_1_5000.csv"
    batch_size = 128
    output_filename = f"/home/ginasohn/step_tl/dynamic_par/azure_trace/std_analysis_results_b{batch_size}_2.csv"

    try:
        results = analyze_context_tokens_std(
            input_filename, output_filename, batch_size
        )

        # Display first few results
        print("\nFirst 5 results:")
        print(results.head())

    except FileNotFoundError:
        print(f"Error: Could not find file '{input_filename}'")
        print("Please make sure the file exists in the current directory")
    except KeyError:
        print("Error: 'ContextTokens' column not found in the CSV file")
        print("Please check that the column name is correct")
    except Exception as e:
        print(f"An error occurred: {e}")
