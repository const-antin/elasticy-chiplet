/// Implementation of the K-Means clustering algorithm.
/// Example Usage: Can be used to determine for which channels SIMD width should be increased
///                in a hardware design by clustering the channels based on their utilization.

use rand::seq::SliceRandom;
use rand::thread_rng;

fn euclidean_distance(a: &[f64], b: &[f64]) -> f64 {
    a.iter().zip(b.iter()).map(|(x, y)| (x - y).powi(2)).sum::<f64>().sqrt()
}

fn assign_clusters(data: &[Vec<f64>], centroids: &[Vec<f64>]) -> Vec<usize> {
    data.iter()
        .map(|point| {
            centroids
                .iter()
                .enumerate()
                .min_by(|(_, c1), (_, c2)| {
                    euclidean_distance(point, c1)
                        .partial_cmp(&euclidean_distance(point, c2))
                        .unwrap()
                })
                .unwrap()
                .0
        })
        .collect()
}

fn update_centroids(data: &[Vec<f64>], clusters: &[usize], k: usize) -> Vec<Vec<f64>> {
    let mut new_centroids = vec![vec![0.0; data[0].len()]; k];
    let mut counts = vec![0; k];

    for (point, &cluster) in data.iter().zip(clusters) {
        for (i, value) in point.iter().enumerate() {
            new_centroids[cluster][i] += value;
        }
        counts[cluster] += 1;
    }

    for (centroid, &count) in new_centroids.iter_mut().zip(&counts) {
        if count > 0 {
            for value in centroid.iter_mut() {
                *value /= count as f64;
            }
        }
    }

    new_centroids
}

pub(crate) fn k_means(data: &[Vec<f64>], k: usize, max_iters: usize) -> (Vec<Vec<f64>>, Vec<usize>) {
    let mut rng = thread_rng();

    // Randomly initialize centroids
    let mut centroids = data.choose_multiple(&mut rng, k).cloned().collect::<Vec<_>>();

    for _ in 0..max_iters {
        // Assign data points to the closest centroids
        let clusters = assign_clusters(data, &centroids);

        // Update centroids based on current cluster assignments
        let new_centroids = update_centroids(data, &clusters, k);

        // Check for convergence
        if new_centroids == centroids {
            return (new_centroids, clusters);
        }

        centroids = new_centroids;
    }

    let clusters = assign_clusters(data, &centroids);
    (centroids, clusters)
}

// Input: Tuples of (f64, T). 
// Process: Data is partitioned into two clusters. 
// Output: Returns the values of the cluster with the larger centroid value.

#[allow(dead_code)]
pub(crate) fn get_values_in_larger_cluster<T>(data: &[(f64, T)]) -> Vec<&T> {
    let k = 2;
    let max_iters = 100;

    // Extract the f64 values for clustering
    let data_points: Vec<Vec<f64>> = data.iter().map(|&(value, _)| vec![value]).collect();

    // Perform K-Means clustering
    let (centroids, clusters) = k_means(&data_points, k, max_iters);

    // Find the index of the cluster with the larger centroid value
    let larger_cluster_index = if centroids[0][0] > centroids[1][0] { 0 } else { 1 };

    // Collect all usize values belonging to the larger cluster
    data.into_iter()
        .zip(clusters.iter())
        .filter_map(|((_value, label), &cluster)| {
            if cluster == larger_cluster_index {
                Some(label)
            } else {
                None
            }
        })
        .collect()
}

#[test]
fn k_means_test() {
    let data = vec![
        vec![1.0, 2.0],
        vec![1.5, 1.8],
        vec![5.0, 8.0],
        vec![8.0, 8.0],
        vec![1.0, 0.6],
        vec![9.0, 11.0],
    ];

    let k = 2;
    let max_iters = 100;

    let (centroids, clusters) = k_means(&data, k, max_iters);

    println!("Centroids: {:?}", centroids);
    println!("Clusters: {:?}", clusters);
}